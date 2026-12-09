// Mac Limpeza — app de barra de menus (estilo Stats) com as verificações e a limpeza.
// Compilar: ./compilar.sh
import SwiftUI
import AppKit
import ServiceManagement
import Darwin
import UserNotifications
import IOKit
import IOKit.ps

// MARK: - Bateria

struct Bateria {
    var pct = 0
    var naTomada = false, carregando = false, carregada = false
    var saude: Double = 0
    var ciclos = 0
    var tempC: Double = 0
    var capMax = 0, capProjetada = 0          // mAh
    var tensao: Double = 0                    // V
    var correnteMA = 0                        // + carregando, − descarregando
    var adaptadorW = 0
    var adaptadorNome = ""
    var minutosRestantes: Int? = nil          // para esvaziar (na bateria) ou encher (carregando)
    var falha = false
    var potenciaW: Double { abs(tensao * Double(correnteMA) / 1000) }

    var estadoTexto: String {
        if naTomada {
            if carregando { return minutosRestantes.map { "Carregando · cheia em \(tempo($0))" } ?? "Carregando" }
            return carregada || pct >= 99 ? "Na tomada · carregada" : "Na tomada · sem carregar"
        }
        return minutosRestantes.map { "Na bateria · \(tempo($0)) restantes" } ?? "Na bateria · calculando…"
    }
    var simbolo: String {
        if naTomada { return carregando ? "battery.100.bolt" : "powerplug.fill" }
        return pct > 75 ? "battery.100" : pct > 50 ? "battery.75" : pct > 25 ? "battery.50" : pct > 10 ? "battery.25" : "battery.0"
    }
}

func tempo(_ min: Int) -> String { min >= 60 ? "\(min / 60) h \(String(format: "%02d", min % 60))" : "\(min) min" }

func lerBateria() -> Bateria? {
    let servico = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
    guard servico != 0 else { return nil }
    defer { IOObjectRelease(servico) }
    var props: Unmanaged<CFMutableDictionary>?
    guard IORegistryEntryCreateCFProperties(servico, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
          let d = props?.takeRetainedValue() as? [String: Any],
          (d["BatteryInstalled"] as? Bool) ?? true else { return nil }
    func n(_ k: String) -> Int64? { (d[k] as? NSNumber)?.int64Value }

    var b = Bateria()
    b.naTomada = d["ExternalConnected"] as? Bool ?? false
    b.carregando = d["IsCharging"] as? Bool ?? false
    b.carregada = d["FullyCharged"] as? Bool ?? false
    b.ciclos = Int(n("CycleCount") ?? 0)
    b.tempC = Double(n("Temperature") ?? 0) / 100
    b.tensao = Double(n("Voltage") ?? 0) / 1000
    b.correnteMA = Int(Int32(truncatingIfNeeded: n("Amperage") ?? 0))   // vem como número sem sinal
    b.capMax = Int(n("AppleRawMaxCapacity") ?? n("MaxCapacity") ?? 0)
    if let dados = d["BatteryData"] as? [String: Any], let dc = (dados["DesignCapacity"] as? NSNumber)?.intValue {
        b.capProjetada = dc
    } else {
        b.capProjetada = Int(n("DesignCapacity") ?? 0)
    }
    b.saude = b.capProjetada > 0 ? min(100, 100 * Double(b.capMax) / Double(b.capProjetada)) : 0
    b.falha = (n("PermanentFailureStatus") ?? 0) != 0
    if let a = d["AdapterDetails"] as? [String: Any] {
        b.adaptadorW = (a["Watts"] as? NSNumber)?.intValue ?? 0
        b.adaptadorNome = a["Name"] as? String ?? ""
    }
    let t = b.naTomada ? n("AvgTimeToFull") : n("AvgTimeToEmpty")
    if let t = t, t > 0, t < 65535 { b.minutosRestantes = Int(t) }

    // A porcentagem vem do mesmo lugar que o ícone do macOS usa.
    b.pct = b.capMax > 0 ? Int((100 * Double(n("CurrentCapacity") ?? 0) / Double(b.capMax)).rounded()) : 0
    if let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
       let lista = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] {
        for fonte in lista {
            if let desc = IOPSGetPowerSourceDescription(info, fonte)?.takeUnretainedValue() as? [String: Any],
               let atual = desc[kIOPSCurrentCapacityKey] as? Int, let maximo = desc[kIOPSMaxCapacityKey] as? Int, maximo > 0 {
                b.pct = Int((100 * Double(atual) / Double(maximo)).rounded())
            }
        }
    }
    return b
}

// MARK: - Modo Alívio: proteções e notificações

/// Apps em que o Modo Alívio nunca mexe sozinho (áudio ao vivo, sistema e o próprio Claude).
let PROTEGIDOS_ALIVIO = [
    "com.apple.logic", "com.apple.mainstage", "com.apple.garageband", "com.cockos.reaper", "com.waves",
    "com.avid", "com.ableton", "com.native-instruments", "com.ikmultimedia", "com.celemony", "com.xlnaudio",
    "com.maclimpeza", "com.apple.finder", "com.apple.ActivityMonitor", "com.anthropic",
]

private var cacheBundle: [String: String] = [:]
func bundleID(_ caminho: String) -> String {
    if let b = cacheBundle[caminho] { return b }
    let b = Bundle(path: caminho)?.bundleIdentifier ?? ""
    cacheBundle[caminho] = b
    return b
}

func protegidoAlivio(_ caminho: String) -> Bool {
    let b = bundleID(caminho).lowercased()
    let c = caminho.lowercased()
    return PROTEGIDOS_ALIVIO.contains { b.hasPrefix($0.lowercased()) }
        || c.contains("/waves/") || c.contains("ik multimedia") || c.contains("native instruments")
}

final class Notificacoes: NSObject, UNUserNotificationCenterDelegate {
    var aoFechar: ((String) -> Void)?

    func userNotificationCenter(_ c: UNUserNotificationCenter, didReceive r: UNNotificationResponse,
                                withCompletionHandler done: @escaping () -> Void) {
        if r.actionIdentifier == "FECHAR", let p = r.notification.request.content.userInfo["caminho"] as? String {
            DispatchQueue.main.async { self.aoFechar?(p) }
        }
        done()
    }

    func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification,
                                withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .sound])
    }
}

// MARK: - Medições do sistema

struct Medida {
    var cpuPct: Double = 0
    var ramUsada: Double = 0      // GB
    var ramTotal: Double = 0      // GB
    var pressao: Int = 1          // 1 normal, 2 atenção, 4 crítica
    var swapGB: Double = 0
    var discoLivre: Double = 0    // GB
    var discoTotal: Double = 0    // GB
    var carga: [Double] = [0, 0, 0]
    var nucleos: Int = 1
    var ligadoHoras: Double = 0
}

final class LeitorCPU {
    private var anterior: [UInt64] = []

    func ler() -> Double {
        var ncpu: natural_t = 0
        var info: processor_info_array_t?
        var count: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &ncpu, &info, &count) == KERN_SUCCESS,
              let info = info else { return 0 }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: info)),
                          vm_size_t(Int(count) * MemoryLayout<integer_t>.stride))
        }
        var atual: [UInt64] = []
        for i in 0..<Int(ncpu) {
            let b = Int(CPU_STATE_MAX) * i
            let user = UInt64(UInt32(bitPattern: info[b + Int(CPU_STATE_USER)]))
            let sys = UInt64(UInt32(bitPattern: info[b + Int(CPU_STATE_SYSTEM)]))
            let nice = UInt64(UInt32(bitPattern: info[b + Int(CPU_STATE_NICE)]))
            let idle = UInt64(UInt32(bitPattern: info[b + Int(CPU_STATE_IDLE)]))
            atual += [user + sys + nice, idle]
        }
        defer { anterior = atual }
        guard anterior.count == atual.count else { return 0 }
        var ocupado: UInt64 = 0, total: UInt64 = 0
        for i in stride(from: 0, to: atual.count, by: 2) {
            let o = atual[i] &- anterior[i], l = atual[i + 1] &- anterior[i + 1]
            ocupado += o; total += o + l
        }
        return total == 0 ? 0 : 100.0 * Double(ocupado) / Double(total)
    }
}

func sysctlValor<T>(_ nome: String, _ padrao: T) -> T {
    var v = padrao
    var tam = MemoryLayout<T>.size
    return sysctlbyname(nome, &v, &tam, nil, 0) == 0 ? v : padrao
}

func lerMedida(_ cpu: LeitorCPU) -> Medida {
    var m = Medida()
    m.cpuPct = cpu.ler()

    var stats = vm_statistics64()
    var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
    let kr = withUnsafeMutablePointer(to: &stats) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
        }
    }
    var pagina: vm_size_t = 0
    host_page_size(mach_host_self(), &pagina)
    if kr == KERN_SUCCESS {
        let paginas = UInt64(stats.active_count) + UInt64(stats.wire_count) + UInt64(stats.compressor_page_count)
        m.ramUsada = Double(paginas * UInt64(pagina)) / 1_073_741_824
    }
    m.ramTotal = Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824
    m.pressao = Int(sysctlValor("kern.memorystatus_vm_pressure_level", Int32(1)))
    let swap = sysctlValor("vm.swapusage", xsw_usage())
    m.swapGB = Double(swap.xsu_used) / 1_073_741_824

    var s = statfs()
    if statfs("/System/Volumes/Data", &s) == 0 {
        m.discoLivre = Double(UInt64(s.f_bavail) * UInt64(s.f_bsize)) / 1_073_741_824
        m.discoTotal = Double(UInt64(s.f_blocks) * UInt64(s.f_bsize)) / 1_073_741_824
    }
    var l = [Double](repeating: 0, count: 3)
    getloadavg(&l, 3)
    m.carga = l
    m.nucleos = ProcessInfo.processInfo.activeProcessorCount
    let boot = sysctlValor("kern.boottime", timeval())
    m.ligadoHoras = (Date().timeIntervalSince1970 - Double(boot.tv_sec)) / 3600
    return m
}

// MARK: - Processos

struct GrupoApp: Identifiable {
    var id: String { chave }
    let chave: String
    let nome: String
    let caminhoApp: String?   // só apps em /Applications podem ser fechados
    var ramMB: Double
    var cpu: Double           // % de um núcleo (como o ps)
    var processos: Int
    var pids: [Int32] = []
}

func rodar(_ exe: String, _ args: [String]) -> String {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: exe)
    p.arguments = args
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = FileHandle.nullDevice
    do { try p.run() } catch { return "" }
    let dados = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return String(decoding: dados, as: UTF8.self)
}

func lerProcessos() -> [GrupoApp] {
    let home = NSHomeDirectory()
    var grupos: [String: GrupoApp] = [:]
    for linha in rodar("/bin/ps", ["-Axo", "pid=,rss=,pcpu=,comm="]).split(separator: "\n") {
        let partes = linha.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
        guard partes.count == 4, let pid = Int32(partes[0]), let rss = Double(partes[1]), let cpu = Double(partes[2]) else { continue }
        let cmd = String(partes[3])
        var chave = cmd, nome = (cmd as NSString).lastPathComponent, caminho: String? = nil
        if let r = cmd.range(of: ".app/") {
            let app = String(cmd[..<r.lowerBound]) + ".app"
            chave = app
            nome = ((app as NSString).lastPathComponent as NSString).deletingPathExtension
            if app.hasPrefix("/Applications/") || app.hasPrefix(home + "/Applications/") { caminho = app }
        }
        var g = grupos[chave] ?? GrupoApp(chave: chave, nome: nome, caminhoApp: caminho, ramMB: 0, cpu: 0, processos: 0)
        g.ramMB += rss / 1024
        g.cpu += cpu
        g.processos += 1
        g.pids.append(pid)
        grupos[chave] = g
    }
    return Array(grupos.values)
}

struct Agente: Identifiable {
    var id: String { arquivo }
    let arquivo: String
    let nome: String
    let tipo: String
    let rodando: Bool
}

func lerAgentes() -> [Agente] {
    let rodando = rodar("/bin/ps", ["-Axo", "comm="])
    var out: [Agente] = []
    let fm = FileManager.default
    for (base, tipo) in [("/Library/LaunchAgents", "Todos os usuários"),
                         ("/Library/LaunchDaemons", "Serviço do sistema"),
                         (NSHomeDirectory() + "/Library/LaunchAgents", "Seu usuário")] {
        for f in ((try? fm.contentsOfDirectory(atPath: base)) ?? []).sorted()
        where f.hasSuffix(".plist") && !f.hasPrefix("com.apple.") && !f.hasPrefix("com.maclimpeza") {
            let caminho = base + "/" + f
            var prog = ""
            if let d = NSDictionary(contentsOfFile: caminho) {
                prog = (d["Program"] as? String) ?? ((d["ProgramArguments"] as? [String])?.first ?? "")
            }
            out.append(Agente(arquivo: caminho, nome: (f as NSString).deletingPathExtension, tipo: tipo,
                              rodando: !prog.isEmpty && rodando.contains(prog)))
        }
    }
    return out
}

// MARK: - Relatório (gerado pelo limpeza.py)

struct ItemRelatorio: Identifiable, Hashable {
    var id: String { categoria + "|" + caminho + "|" + nome }
    let categoria, nome, caminho, nota: String
    let gb: Double
    let apagavel: Bool
}

struct Relatorio {
    let geradoEm: String
    let dataArquivo: Date
    let itens: [ItemRelatorio]
    let recomendacoes: [String]
}

let CATEGORIAS: [(id: String, titulo: String, sub: String, cor: Color)] = [
    ("cache", "Caches e lixo", "Seguro apagar", .green),
    ("resto", "Restos de apps desinstalados", "Provavelmente pode apagar", .blue),
    ("app", "Apps que você instalou", "Pode desinstalar e reinstalar", .purple),
    ("audio", "Plugins de áudio", "Remover pelo instalador do fabricante", .orange),
    ("dados_app", "Dados de apps", "Somem ao desinstalar o app", .pink),
    ("seus", "Seus arquivos", "Você decide", .gray),
    ("dev", "Ferramentas de desenvolvedor", "Só se não usar", Color(red: 0.42, green: 0.56, blue: 0.14)),
    ("protegido", "Protegidos", "NÃO apagar", .red),
    ("outros", "Vários arquivos pequenos", "Não compensa mexer", Color.gray.opacity(0.5)),
    ("oculto", "Parte oculta do macOS", "Mensagens, Mail, Spotlight…", Color(red: 0.2, green: 0.29, blue: 0.37)),
    ("sistema", "Sistema (macOS)", "Não dá para apagar", Color.secondary),
]

/// O motor de análise vai dentro do app (Contents/Resources/limpeza.py); os relatórios ficam em
/// ~/Library/Application Support/MacLimpeza, para o app funcionar de qualquer pasta.
let PASTA_DADOS: String = {
    let p = NSHomeDirectory() + "/Library/Application Support/MacLimpeza"
    try? FileManager.default.createDirectory(atPath: p, withIntermediateDirectories: true)
    return p
}()
let MOTOR = Bundle.main.path(forResource: "limpeza", ofType: "py") ?? NSHomeDirectory() + "/MacLimpeza/limpeza.py"
let RELATORIO_JSON = PASTA_DADOS + "/relatorio.json"
let RELATORIO_HTML = PASTA_DADOS + "/relatorio.html"

func lerRelatorio() -> Relatorio? {
    guard let dados = FileManager.default.contents(atPath: RELATORIO_JSON), !dados.isEmpty,
          let j = try? JSONSerialization.jsonObject(with: dados) as? [String: Any],
          let itens = j["itens"] as? [[String: Any]] else { return nil }
    let data = (try? FileManager.default.attributesOfItem(atPath: RELATORIO_JSON)[.modificationDate] as? Date) ?? Date()
    return Relatorio(
        geradoEm: j["gerado_em"] as? String ?? "?",
        dataArquivo: data,
        itens: itens.map {
            ItemRelatorio(categoria: $0["categoria"] as? String ?? "",
                          nome: $0["nome"] as? String ?? "",
                          caminho: $0["caminho"] as? String ?? "",
                          nota: $0["nota"] as? String ?? "",
                          gb: (($0["kb"] as? NSNumber)?.doubleValue ?? 0) / 1_048_576,
                          apagavel: $0["apagavel"] as? Bool ?? false)
        },
        recomendacoes: j["recomendacoes"] as? [String] ?? [])
}

// MARK: - Verificações

enum Estado { case ok, atencao, ruim
    var cor: Color { self == .ok ? .green : self == .atencao ? .orange : .red }
    var icone: String { self == .ok ? "checkmark.circle.fill" : self == .atencao ? "exclamationmark.triangle.fill" : "xmark.octagon.fill" }
}

enum Acao { case limpeza, apps, analisar, armazenamento, itensInicio, monitor }

struct Verificacao: Identifiable {
    let id: String
    let titulo: String
    let detalhe: String
    let estado: Estado
    var acao: (rotulo: String, tipo: Acao)? = nil
}

// MARK: - Estado do app

@MainActor
final class Monitor: ObservableObject {
    static let limiteLivreGB = 15.0

    @Published var m = Medida()
    @Published var apps: [GrupoApp] = []
    @Published var agentes: [Agente] = []
    @Published var bateria: Bateria? = lerBateria()
    @Published var bateriaNaBarra = (UserDefaults.standard.object(forKey: "bateriaNaBarra") as? Bool) ?? true {
        didSet { UserDefaults.standard.set(bateriaNaBarra, forKey: "bateriaNaBarra"); gerarImagemBarra() }
    }
    @Published var relatorio: Relatorio? = lerRelatorio()
    @Published var analisando = false
    @Published var inicioAnalise: Date? = nil
    @Published var mensagem: String? = nil
    @Published var marcados: Set<String> = []
    @Published var aba = 0

    // MARK: Modo Alívio — ajustes (salvos)
    private static let ud = UserDefaults.standard
    @Published var alivioAviso = (Monitor.ud.object(forKey: "alivioAviso") as? Bool) ?? true {
        didSet { Monitor.ud.set(alivioAviso, forKey: "alivioAviso"); if alivioAviso { pedirPermissaoNotificacao() } }
    }
    @Published var alivioPrioridade = Monitor.ud.bool(forKey: "alivioPrioridade") {
        didSet { Monitor.ud.set(alivioPrioridade, forKey: "alivioPrioridade"); if !alivioPrioridade { devolverTudo("nível 2 desligado") } }
    }
    @Published var alivioFechar = Monitor.ud.bool(forKey: "alivioFechar") {
        didSet { Monitor.ud.set(alivioFechar, forKey: "alivioFechar") }
    }
    @Published var listaFechar: [String] = Monitor.ud.stringArray(forKey: "listaFechar") ?? [] {
        didSet { Monitor.ud.set(listaFechar, forKey: "listaFechar") }
    }
    @Published var minutosOcioso = (Monitor.ud.object(forKey: "minutosOcioso") as? Int) ?? 15 {
        didSet { Monitor.ud.set(minutosOcioso, forKey: "minutosOcioso") }
    }
    @Published var historico: [String] = Monitor.ud.stringArray(forKey: "historicoAlivio") ?? []

    // MARK: Modo Alívio — estado
    @Published var aliviando = false
    @Published var motivoAperto = ""
    @Published var sugestaoFechar: GrupoApp? = nil
    @Published private(set) var reduzidos: [String: [Int32]] = [:]   // caminho do app → pids em segundo plano
    private var ultimoUso: [String: Date] = [:]
    private var ultimoAviso = Date.distantPast
    private var ultimoFechamento = Date.distantPast
    private let inicio = Date()
    private let notificacoes = Notificacoes()
    private var permissaoNotificacao = false

    private let cpu = LeitorCPU()
    private var timerRapido: Timer?
    private var timerLento: Timer?

    init() {
        m = lerMedida(cpu)
        // Desenhar com ImageRenderer durante a criação da cena derruba o app: espera o próximo ciclo.
        DispatchQueue.main.async { [weak self] in self?.gerarImagemBarra() }
        timerRapido = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.atualizarRapido() }
        }
        timerLento = Timer.scheduledTimer(withTimeInterval: 6, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.atualizarLento() }
        }
        atualizarLento()
        prepararAlivio()
    }

    // MARK: - Modo Alívio

    private func prepararAlivio() {
        notificacoes.aoFechar = { [weak self] caminho in self?.fecharCaminho(caminho, origem: "pela notificação") }
        UNUserNotificationCenter.current().delegate = notificacoes
        if alivioAviso { pedirPermissaoNotificacao() }

        // Quando você abre um app, ele volta à prioridade normal na hora.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated { self?.appAtivado(app) }
        }
        // Ao sair do Mac Limpeza, devolve a prioridade de tudo.
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.devolverTudo("Mac Limpeza fechado") }
        }
    }

    func pedirPermissaoNotificacao() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { ok, _ in
            DispatchQueue.main.async { self.permissaoNotificacao = ok }
        }
    }

    func registrar(_ texto: String) {
        let f = DateFormatter()
        f.dateFormat = "dd/MM HH:mm"
        historico.insert(f.string(from: Date()) + " — " + texto, at: 0)
        if historico.count > 80 { historico.removeLast(historico.count - 80) }
        Monitor.ud.set(historico, forKey: "historicoAlivio")
    }

    private func appAtivado(_ app: NSRunningApplication?) {
        guard let c = app?.bundleURL?.path else { return }
        ultimoUso[c] = Date()
        if reduzidos[c] != nil { devolver(c, motivo: "você abriu o app") }
    }

    /// Roda a cada 2 s. Aperto = CPU ≥ 90% em média por 3 min, ou memória em pressão alta/crítica.
    private func avaliarAlivio() {
        let cpuAlta = historicoCPU.count >= 90 && cpuMedia >= 90
        let ramAlta = m.pressao >= 2
        if cpuAlta || ramAlta {
            let motivo = ramAlta ? "memória em pressão \(m.pressao >= 4 ? "crítica" : "alta")"
                                 : "processador em \(Int(cpuMedia.rounded()))% há 3 minutos"
            if !aliviando {
                aliviando = true
                registrar("Mac apertado: \(motivo).")
            }
            motivoAperto = motivo
            sugestaoFechar = maiorCulpado(porMemoria: ramAlta)
            if alivioAviso && Date().timeIntervalSince(ultimoAviso) > 600 { avisar(motivo: motivo) }
            if alivioPrioridade { reduzirSegundoPlano() }
            if alivioFechar && Date().timeIntervalSince(ultimoFechamento) > 120 { fecharOciosos() }
        } else if aliviando && cpuMedia < 60 && m.pressao == 1 {
            aliviando = false
            sugestaoFechar = nil
            registrar("Mac aliviou.")
            devolverTudo("Mac aliviou")
        }
    }

    /// O app (que dá para fechar e não é protegido) que mais pesa, de preferência um que não esteja na frente.
    func maiorCulpado(porMemoria: Bool) -> GrupoApp? {
        let frente = NSWorkspace.shared.frontmostApplication?.bundleURL?.path
        let ok = apps.filter { $0.caminhoApp != nil && !protegidoAlivio($0.caminhoApp!) }
            .sorted { porMemoria ? $0.ramMB > $1.ramMB : $0.cpu > $1.cpu }
        return ok.first { $0.caminhoApp != frente } ?? ok.first
    }

    func avisar(motivo: String, teste: Bool = false) {
        ultimoAviso = Date()
        let culpado = sugestaoFechar ?? maiorCulpado(porMemoria: m.pressao >= 2)
        var corpo = teste ? "Teste do Modo Alívio. " : ""
        corpo += "O Mac está apertado (\(motivo))."
        if let c = culpado {
            let peso = m.pressao >= 2 || teste ? (c.ramMB >= 1024 ? String(format: "%.1f GB", c.ramMB / 1024) : "\(Int(c.ramMB)) MB")
                                               : "\(Int((c.cpu / Double(max(m.nucleos, 1))).rounded()))% da CPU"
            corpo += " Quem mais pesa: \(c.nome) (\(peso))."
        }
        if !permissaoNotificacao {
            // Sem permissão de notificação: avisa no próprio painel e pela notificação simples do macOS.
            mensagem = corpo + (culpado != nil ? " Use o botão Fechar na aba Alívio." : "")
            let texto = corpo.replacingOccurrences(of: "\"", with: "'")
            _ = rodar("/usr/bin/osascript", ["-e", "display notification \"\(texto)\" with title \"Mac Limpeza\""])
            if !teste { registrar("Aviso enviado.") }
            return
        }
        let conteudo = UNMutableNotificationContent()
        conteudo.title = "Mac Limpeza"
        conteudo.body = corpo
        conteudo.sound = .default
        if let c = culpado, let caminho = c.caminhoApp {
            let acao = UNNotificationAction(identifier: "FECHAR", title: "Fechar \(c.nome)", options: [])
            let categoria = UNNotificationCategory(identifier: "ALIVIO", actions: [acao], intentIdentifiers: [])
            UNUserNotificationCenter.current().setNotificationCategories([categoria])
            conteudo.categoryIdentifier = "ALIVIO"
            conteudo.userInfo = ["caminho": caminho]
        }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: conteudo, trigger: nil))
        if !teste { registrar("Aviso enviado" + (culpado.map { ": \($0.nome) é quem mais pesa." } ?? ".")) }
    }

    /// Nível 2: apps em segundo plano passam a ceder a vez (não fecha nada).
    private func reduzirSegundoPlano() {
        let frente = NSWorkspace.shared.frontmostApplication?.bundleURL?.path
        for g in apps {
            guard let c = g.caminhoApp, c != frente, !protegidoAlivio(c), g.ramMB > 150 || g.cpu > 5 else { continue }
            let ja = Set(reduzidos[c] ?? [])
            let novos = g.pids.filter { !ja.contains($0) }
            guard !novos.isEmpty else { continue }
            var ok: [Int32] = []
            for p in novos where setpriority(PRIO_DARWIN_PROCESS, id_t(p), PRIO_DARWIN_BG) == 0 { ok.append(p) }
            guard !ok.isEmpty else { continue }
            if ja.isEmpty { registrar("Prioridade reduzida: \(g.nome) (estava em segundo plano).") }
            reduzidos[c, default: []] += ok
        }
    }

    private func devolver(_ caminho: String, motivo: String) {
        guard let pids = reduzidos.removeValue(forKey: caminho) else { return }
        for p in pids { _ = setpriority(PRIO_DARWIN_PROCESS, id_t(p), 0) }
        let nome = ((caminho as NSString).lastPathComponent as NSString).deletingPathExtension
        registrar("Prioridade devolvida: \(nome) (\(motivo)).")
    }

    func devolverTudo(_ motivo: String) {
        guard !reduzidos.isEmpty else { return }
        let n = reduzidos.count
        for (_, pids) in reduzidos { for p in pids { _ = setpriority(PRIO_DARWIN_PROCESS, id_t(p), 0) } }
        reduzidos = [:]
        registrar("Prioridade devolvida a \(n) app(s) (\(motivo)).")
    }

    /// Nível 3: fecha UM app da sua lista que esteja sem uso há X minutos (o mais pesado).
    private func fecharOciosos() {
        let frente = NSWorkspace.shared.frontmostApplication?.bundleURL?.path
        let agora = Date()
        let candidatos = NSWorkspace.shared.runningApplications.compactMap { app -> (NSRunningApplication, String, Double)? in
            guard let c = app.bundleURL?.path, listaFechar.contains(c), c != frente, !protegidoAlivio(c) else { return nil }
            let desde = ultimoUso[c] ?? max(app.launchDate ?? inicio, inicio)
            let ocioso = agora.timeIntervalSince(desde)
            guard ocioso >= Double(minutosOcioso * 60) else { return nil }
            let ram = apps.first { $0.caminhoApp == c }?.ramMB ?? 0
            return (app, c, ram)
        }
        guard let (app, c, _) = candidatos.max(by: { $0.2 < $1.2 }) else { return }
        ultimoFechamento = agora
        app.terminate()
        let nome = ((c as NSString).lastPathComponent as NSString).deletingPathExtension
        let min = Int(agora.timeIntervalSince(ultimoUso[c] ?? max(app.launchDate ?? inicio, inicio)) / 60)
        registrar("Fechado automaticamente: \(nome) (sem uso há \(min) min).")
    }

    func fecharCaminho(_ caminho: String, origem: String) {
        let alvo = NSWorkspace.shared.runningApplications.filter { $0.bundleURL?.path == caminho }
        guard !alvo.isEmpty else { return }
        alvo.forEach { $0.terminate() }
        let nome = ((caminho as NSString).lastPathComponent as NSString).deletingPathExtension
        registrar("Fechado \(origem): \(nome).")
        mensagem = "Pedi para o \(nome) fechar. Se tiver algo sem salvar, ele vai perguntar."
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.atualizarLento() }
    }

    /// Apps abertos que podem entrar na lista do nível 3.
    var appsParaLista: [(caminho: String, nome: String)] {
        var vistos = Set<String>()
        var out: [(String, String)] = []
        for a in NSWorkspace.shared.runningApplications where a.activationPolicy == .regular {
            guard let c = a.bundleURL?.path, !protegidoAlivio(c), !vistos.contains(c) else { continue }
            vistos.insert(c)
            out.append((c, a.localizedName ?? ((c as NSString).lastPathComponent as NSString).deletingPathExtension))
        }
        for c in listaFechar where !vistos.contains(c) {
            out.append((c, ((c as NSString).lastPathComponent as NSString).deletingPathExtension))
        }
        return out.sorted { $0.1.localizedCaseInsensitiveCompare($1.1) == .orderedAscending }
    }

    @Published var imagemBarra = NSImage(size: NSSize(width: 1, height: 1))

    /// Uso real da CPU nas últimas leituras (a cada 2 s → 90 leituras = 3 minutos).
    private var historicoCPU: [Double] = []
    var cpuMedia: Double { historicoCPU.isEmpty ? m.cpuPct : historicoCPU.reduce(0, +) / Double(historicoCPU.count) }
    var minutosMedidos: Int { max(1, historicoCPU.count * 2 / 60) }

    func atualizarRapido() {
        m = lerMedida(cpu)
        historicoCPU.append(m.cpuPct)
        if historicoCPU.count > 90 { historicoCPU.removeFirst(historicoCPU.count - 90) }
        avaliarAlivio()
        gerarImagemBarra()
    }

    /// Desenha o rótulo da barra de menus como imagem “template” (o macOS pinta de branco ou preto conforme o tema).
    func gerarImagemBarra() {
        let r = ImageRenderer(content: RotuloBarra(
            cpu: "\(Int(m.cpuPct.rounded()))%", cpuNivel: m.cpuPct / 100,
            ram: String(format: "%.1f GB", m.ramUsada).replacingOccurrences(of: ".", with: ","),
            ramNivel: m.ramTotal > 0 ? m.ramUsada / m.ramTotal : 0,
            livre: String(format: "%.0f GB", m.discoLivre),
            discoNivel: m.discoTotal > 0 ? 1 - m.discoLivre / m.discoTotal : 0,
            bat: bateriaNaBarra ? bateria.map { "\($0.pct)%" } : nil,
            batNivel: Double(bateria?.pct ?? 0) / 100,
            batTomada: bateria?.naTomada ?? false,
            alerta: estadoGeral != .ok))
        r.scale = NSScreen.main?.backingScaleFactor ?? 2
        if let img = r.nsImage {
            img.isTemplate = true
            imagemBarra = img
        }
    }

    func atualizarLento() {
        DispatchQueue.global(qos: .utility).async {
            let p = lerProcessos(), a = lerAgentes(), b = lerBateria()
            DispatchQueue.main.async { self.apps = p; self.agentes = a; self.bateria = b }
        }
    }

    // ---- rótulo da barra de menus
    var rotulo: String {
        String(format: "CPU %.0f%%  RAM %.1f  ▪ %.0f GB", m.cpuPct, m.ramUsada, m.discoLivre)
    }
    /// O ⚠️ da barra ignora o desgaste da bateria (não muda e acenderia o alerta para sempre); só falha conta.
    var estadoGeral: Estado {
        let e = verificacoes.filter { $0.id != "bateria" || bateria?.falha == true }.map(\.estado)
        return e.contains(.ruim) ? .ruim : e.contains(.atencao) ? .atencao : .ok
    }

    var appsRAM: [GrupoApp] { Array(apps.sorted { $0.ramMB > $1.ramMB }.prefix(8)) }
    var appsCPU: [GrupoApp] { Array(apps.filter { $0.cpu >= 1 }.sorted { $0.cpu > $1.cpu }.prefix(6)) }

    func cpuDe(_ nomes: [String]) -> Double {
        apps.filter { g in nomes.contains { g.nome.hasPrefix($0) } }.reduce(0) { $0 + $1.cpu } / Double(max(m.nucleos, 1))
    }

    // ---- as mesmas verificações que fizemos na conversa
    var verificacoes: [Verificacao] {
        var v: [Verificacao] = []
        let livre = m.discoLivre
        v.append(Verificacao(id: "disco", titulo: "Espaço livre: \(gb(livre))",
            detalhe: livre >= Monitor.limiteLivreGB ? "Saudável (ideal: 15 GB ou mais)." :
                     "Abaixo de 15 GB o Mac fica lento e pode travar atualizações.",
            estado: livre >= Monitor.limiteLivreGB ? .ok : livre >= 5 ? .atencao : .ruim,
            acao: livre >= Monitor.limiteLivreGB ? nil : ("Limpar", .limpeza)))

        let pressao: Estado = m.pressao >= 4 ? .ruim : (m.pressao == 2 || m.swapGB > 1) ? .atencao : .ok
        v.append(Verificacao(id: "ram", titulo: "Memória: \(String(format: "%.1f", m.ramUsada)) de \(Int(m.ramTotal.rounded())) GB",
            detalhe: pressao == .ok ? "Pressão normal, sem memória virtual pesada." :
                     "Memória apertada (memória virtual: \(gb(m.swapGB))). Feche apps que não está usando.",
            estado: pressao, acao: pressao == .ok ? nil : ("Ver apps", .apps)))

        // Usa o uso REAL da CPU em média (a "carga" do macOS fica inflada neste Mac e assusta à toa).
        let media = cpuMedia
        let janela = "nos últimos \(minutosMedidos) min"
        let eC: Estado = media < 70 ? .ok : media < 90 ? .atencao : .ruim
        v.append(Verificacao(id: "cpu", titulo: "Processador: \(Int(media.rounded()))% em média \(janela)",
            detalhe: eC == .ok ? (media < 40 ? "Tranquilo." : "Trabalhando, mas com folga.") :
                     eC == .atencao ? "Bem ocupado. Se continuar assim, veja quem está usando." :
                                      "Sobrecarregado: o Mac vai ficar lento. Feche o que não estiver usando.",
            estado: eC, acao: eC == .ok ? nil : ("Ver apps", .apps)))

        let spot = cpuDe(["mdworker", "mds", "mdbulkimport"])
        v.append(Verificacao(id: "spotlight", titulo: spot > 15 ? "Spotlight indexando" : "Spotlight em repouso",
            detalhe: spot > 15 ? "Usando \(Int(spot))% da CPU. É temporário (normal depois de reiniciar ou de grandes limpezas)." :
                                 "O índice de busca não está pesando.",
            estado: spot > 15 ? .atencao : .ok))

        let nuvem = cpuDe(["fileproviderd", "bird", "cloudd"])
        v.append(Verificacao(id: "icloud", titulo: nuvem > 10 ? "iCloud sincronizando" : "iCloud em repouso",
            detalhe: nuvem > 10 ? "Usando \(Int(nuvem))% da CPU. É normal depois de mudanças grandes; se Documentos e Mesa estiverem no iCloud, ele sincroniza tudo." :
                                  "Sem sincronização pesada agora.",
            estado: nuvem > 10 ? .atencao : .ok))

        let dias = Int(m.ligadoHoras / 24)
        if let b = bateria {
            let perdeu = max(0, 100 - Int(b.saude.rounded()))
            let eB: Estado = b.falha || b.saude < 70 ? .ruim : b.saude < 80 || b.tempC >= 45 ? .atencao : .ok
            var det: String
            if b.falha {
                det = "O sistema marcou falha na bateria. Leve para avaliação."
            } else if b.saude < 80 {
                det = "Já perdeu \(perdeu)% da capacidade original. É o desgaste normal para \(b.ciclos) ciclos; abaixo de 80% a Apple considera trocar. Dura menos longe da tomada, mas é seguro usar."
            } else {
                det = "Capacidade boa."
            }
            if b.tempC >= 45 { det += " Está quente (\(Int(b.tempC)) °C): deixe o Mac numa superfície dura e ventilada." }
            v.append(Verificacao(id: "bateria", titulo: "Bateria: saúde \(Int(b.saude.rounded()))% · \(b.ciclos) ciclos",
                detalhe: det, estado: eB))
        }

        v.append(Verificacao(id: "ligado", titulo: dias < 1 ? "Ligado há \(Int(m.ligadoHoras)) h" : "Ligado há \(dias) dia(s)",
            detalhe: dias >= 7 ? "Reinicie: libera memória e arquivos apagados que ainda estavam presos." : "Reinicie pelo menos 1 vez por semana.",
            estado: dias >= 7 ? .atencao : .ok))

        let ativos = agentes.filter(\.rodando)
        v.append(Verificacao(id: "fundo", titulo: "\(agentes.count) programas de terceiros iniciam sozinhos",
            detalhe: ativos.isEmpty ? "Nenhum rodando agora." : "Rodando agora: " + ativos.map(\.nome).prefix(4).joined(separator: ", "),
            estado: ativos.count >= 4 ? .atencao : .ok, acao: ("Itens de Início", .itensInicio)))

        if let r = relatorio {
            let idade = Int(Date().timeIntervalSince(r.dataArquivo) / 86400)
            v.append(Verificacao(id: "analise", titulo: "Última análise do disco: \(r.geradoEm)",
                detalhe: idade > 30 ? "Faz mais de um mês. Rode de novo para achar o que limpar." : "Recente.",
                estado: idade > 30 ? .atencao : .ok, acao: ("Analisar", .analisar)))
            let oculto = r.itens.filter { $0.categoria == "oculto" }.reduce(0) { $0 + $1.gb }
            if oculto > 10 {
                v.append(Verificacao(id: "oculto", titulo: "Parte oculta do macOS: \(gb(oculto))",
                    detalhe: "Mensagens, Mail, Safari e Spotlight. Só o macOS mostra: veja em Armazenamento.",
                    estado: .atencao, acao: ("Armazenamento", .armazenamento)))
            }
        } else {
            v.append(Verificacao(id: "analise", titulo: "Disco ainda não analisado",
                detalhe: "A análise leva uns 10 minutos e não apaga nada.", estado: .atencao, acao: ("Analisar", .analisar)))
        }
        return v
    }

    // ---- ações
    func executar(_ a: Acao) {
        switch a {
        case .limpeza: aba = 2
        case .apps: aba = 0
        case .analisar: analisar()
        case .armazenamento: abrirURL("x-apple.systempreferences:com.apple.settings.Storage")
        case .itensInicio: abrirURL("x-apple.systempreferences:com.apple.LoginItems-Settings.extension")
        case .monitor: NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
        }
    }

    func abrirURL(_ s: String) { if let u = URL(string: s) { NSWorkspace.shared.open(u) } }

    func analisar() {
        guard !analisando else { return }
        guard FileManager.default.fileExists(atPath: MOTOR) else {
            mensagem = "Não achei o motor de análise (limpeza.py) dentro do app. Recompile com nativo/compilar.sh."
            return
        }
        analisando = true
        inicioAnalise = Date()
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        p.arguments = [MOTOR, "analisar", "--sem-abrir"]
        var amb = ProcessInfo.processInfo.environment
        amb["MACLIMPEZA_DADOS"] = PASTA_DADOS
        p.environment = amb
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        p.terminationHandler = { proc in
            DispatchQueue.main.async {
                self.analisando = false
                self.relatorio = lerRelatorio()
                self.marcados = []
                self.mensagem = proc.terminationStatus == 0 ? "Análise concluída." : "A análise falhou (código \(proc.terminationStatus))."
            }
        }
        do { try p.run() } catch { analisando = false; mensagem = "Não deu para iniciar a análise: \(error.localizedDescription)" }
    }

    var limpaveis: [ItemRelatorio] {
        (relatorio?.itens ?? [])
            .filter { ($0.categoria == "cache" || $0.categoria == "resto") && $0.apagavel && !$0.caminho.isEmpty
                      && FileManager.default.fileExists(atPath: $0.caminho) }
            .sorted { $0.gb > $1.gb }
    }

    func moverMarcadosParaLixo() {
        let itens = limpaveis.filter { marcados.contains($0.id) }
        guard !itens.isEmpty else { return }
        let total = itens.reduce(0) { $0 + $1.gb }
        let alerta = NSAlert()
        alerta.messageText = "Mover \(itens.count) item(ns) para o Lixo?"
        alerta.informativeText = "Total: \(gb(total)). Dá para desfazer pelo Lixo até você esvaziá-lo. Feche os apps correspondentes antes."
        alerta.addButton(withTitle: "Mover para o Lixo")
        alerta.addButton(withTitle: "Cancelar")
        NSApp.activate(ignoringOtherApps: true)
        guard alerta.runModal() == .alertFirstButtonReturn else { return }
        var ok = 0, liberado = 0.0, erros: [String] = []
        for i in itens {
            do {
                try FileManager.default.trashItem(at: URL(fileURLWithPath: i.caminho), resultingItemURL: nil)
                ok += 1; liberado += i.gb
            } catch { erros.append(i.nome) }
        }
        marcados = []
        mensagem = "\(ok) item(ns) no Lixo (\(gb(liberado))). Esvazie o Lixo para liberar o espaço." +
            (erros.isEmpty ? "" : " Não deu: \(erros.joined(separator: ", ")) (precisa de senha de administrador).")
        objectWillChange.send()
    }

    func esvaziarLixo() {
        let alerta = NSAlert()
        alerta.alertStyle = .warning
        alerta.messageText = "Esvaziar o Lixo?"
        alerta.informativeText = "TUDO o que está no Lixo será apagado para sempre, inclusive o que você jogou lá antes. Não dá para desfazer."
        alerta.addButton(withTitle: "Esvaziar")
        alerta.addButton(withTitle: "Cancelar")
        NSApp.activate(ignoringOtherApps: true)
        guard alerta.runModal() == .alertFirstButtonReturn else { return }
        let antes = m.discoLivre
        mensagem = "Esvaziando o Lixo…"
        DispatchQueue.global().async {
            var erro: NSDictionary?
            NSAppleScript(source: "tell application \"Finder\" to empty trash")?.executeAndReturnError(&erro)
            DispatchQueue.main.async {
                self.atualizarRapido()
                let code = erro?[NSAppleScript.errorNumber] as? Int
                if let code = code, code != -1712 {
                    self.mensagem = "Não deu para esvaziar (permita o Mac Limpeza controlar o Finder em Ajustes → Privacidade → Automação)."
                } else {
                    self.mensagem = "Lixo esvaziado. Liberado até agora: \(gb(max(0, self.m.discoLivre - antes)))."
                }
            }
        }
    }

    func fechar(_ g: GrupoApp) {
        guard let caminho = g.caminhoApp else { return }
        let alvo = NSWorkspace.shared.runningApplications.filter { $0.bundleURL?.path == caminho }
        guard !alvo.isEmpty else { mensagem = "\(g.nome) não é um app que dá para fechar daqui."; return }
        alvo.forEach { $0.terminate() }
        mensagem = "Pedi para o \(g.nome) fechar. Se tiver algo sem salvar, ele vai perguntar."
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.atualizarLento() }
    }

    // ---- abrir ao ligar
    var abreAoLigar: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            do { if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
            catch { mensagem = "Não deu para mudar: \(error.localizedDescription)" }
            objectWillChange.send()
        }
    }
}

func gb(_ v: Double) -> String {
    v >= 1 ? String(format: "%.1f GB", v).replacingOccurrences(of: ".", with: ",") : "\(Int((v * 1024).rounded())) MB"
}

// MARK: - Interface

struct Medidor: View {
    let titulo: String, valor: String, sub: String
    let fracao: Double
    let estado: Estado
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(titulo).font(.caption).foregroundStyle(.secondary)
            Text(valor).font(.system(size: 19, weight: .semibold, design: .rounded)).monospacedDigit()
            ProgressView(value: min(max(fracao, 0), 1)).tint(estado.cor)
            Text(sub).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.05)))
    }
}

struct LinhaApp: View {
    let g: GrupoApp
    let valor: String
    let fracao: Double
    let fechar: (() -> Void)?
    var body: some View {
        HStack(spacing: 8) {
            if let c = g.caminhoApp {
                Image(nsImage: NSWorkspace.shared.icon(forFile: c)).resizable().frame(width: 18, height: 18)
            } else {
                Image(systemName: "gearshape").frame(width: 18, height: 18).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(g.nome).lineLimit(1).font(.callout)
                ProgressView(value: min(max(fracao, 0), 1)).controlSize(.mini)
            }
            Text(valor).monospacedDigit().font(.callout).frame(width: 62, alignment: .trailing)
            if let f = fechar {
                Button("Fechar", action: f).controlSize(.small)
            } else {
                Color.clear.frame(width: 52)
            }
        }
    }
}

struct AbaAgora: View {
    @EnvironmentObject var mon: Monitor
    var body: some View {
        let m = mon.m
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Medidor(titulo: "Processador", valor: "\(Int(m.cpuPct))%",
                        sub: "média \(mon.minutosMedidos) min: \(Int(mon.cpuMedia.rounded()))%",
                        fracao: m.cpuPct / 100, estado: mon.cpuMedia < 70 ? .ok : mon.cpuMedia < 90 ? .atencao : .ruim)
                Medidor(titulo: "Memória", valor: String(format: "%.1f GB", m.ramUsada),
                        sub: m.pressao == 1 ? "pressão normal" : m.pressao == 2 ? "pressão alta" : "pressão crítica",
                        fracao: m.ramUsada / max(m.ramTotal, 1), estado: m.pressao == 1 ? .ok : m.pressao == 2 ? .atencao : .ruim)
                Medidor(titulo: "Disco livre", valor: gb(m.discoLivre),
                        sub: "de \(Int(m.discoTotal)) GB · ideal 15+",
                        fracao: 1 - m.discoLivre / max(m.discoTotal, 1),
                        estado: m.discoLivre >= 15 ? .ok : m.discoLivre >= 5 ? .atencao : .ruim)
            }
            if let b = mon.bateria { CartaoBateria(b: b) }
            Text("Mais memória").font(.headline)
            let maxR = mon.appsRAM.first?.ramMB ?? 1
            ForEach(mon.appsRAM) { g in
                LinhaApp(g: g, valor: g.ramMB >= 1024 ? String(format: "%.1f GB", g.ramMB / 1024) : "\(Int(g.ramMB)) MB",
                         fracao: g.ramMB / maxR, fechar: g.caminhoApp == nil ? nil : { mon.fechar(g) })
            }
            Text("Mais processador agora").font(.headline).padding(.top, 4)
            if mon.appsCPU.isEmpty {
                Text("Nada pesando agora 👍").foregroundStyle(.secondary)
            }
            ForEach(mon.appsCPU) { g in
                let pct = g.cpu / Double(max(m.nucleos, 1))
                LinhaApp(g: g, valor: "\(Int(pct.rounded()))%", fracao: pct / 100,
                         fechar: g.caminhoApp == nil ? nil : { mon.fechar(g) })
            }
        }
    }
}

struct CartaoBateria: View {
    @EnvironmentObject var mon: Monitor
    let b: Bateria

    var corSaude: Color { b.saude >= 80 ? .green : b.saude >= 70 ? .orange : .red }

    func dado(_ rotulo: String, _ valor: String, cor: Color? = nil) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(rotulo).font(.caption2).foregroundStyle(.secondary)
            Text(valor).font(.callout.weight(.medium)).monospacedDigit().foregroundStyle(cor ?? .primary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                // bateria desenhada, como no Stats
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.35), lineWidth: 1.5)
                        .frame(width: 58, height: 28)
                    RoundedRectangle(cornerRadius: 4)
                        .fill(b.pct > 20 ? Color.green : b.pct > 10 ? .orange : .red)
                        .frame(width: max(4, 52 * Double(b.pct) / 100), height: 22).padding(.leading, 3)
                    if b.naTomada {
                        Image(systemName: b.carregando ? "bolt.fill" : "powerplug.fill")
                            .font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
                            .frame(width: 58)
                    }
                }
                .overlay(alignment: .trailing) {
                    RoundedRectangle(cornerRadius: 1.5).fill(Color.primary.opacity(0.35)).frame(width: 3, height: 10).offset(x: 4)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(b.pct)%").font(.system(size: 22, weight: .semibold, design: .rounded)).monospacedDigit()
                    Text(b.estadoTexto).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("Na barra", isOn: Binding(get: { mon.bateriaNaBarra }, set: { mon.bateriaNaBarra = $0 }))
                    .toggleStyle(.checkbox).font(.caption)
            }
            HStack {
                dado("Saúde", "\(Int(b.saude.rounded()))%", cor: corSaude)
                dado("Ciclos", "\(b.ciclos)")
                dado("Temperatura", String(format: "%.0f °C", b.tempC), cor: b.tempC >= 40 ? .orange : nil)
                dado(b.naTomada ? "Carregador" : "Gastando", b.naTomada ? (b.adaptadorW > 0 ? "\(b.adaptadorW) W" : "—")
                                                                      : String(format: "%.1f W", b.potenciaW))
            }
            ProgressView(value: min(b.saude / 100, 1)) {
                Text("Capacidade: \(b.capMax) de \(b.capProjetada) mAh (quando nova)").font(.caption2).foregroundStyle(.secondary)
            }
            .tint(corSaude)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.05)))
    }
}

struct AbaVerificacoes: View {
    @EnvironmentObject var mon: Monitor
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(mon.verificacoes) { v in
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: v.estado.icone).foregroundStyle(v.estado.cor).font(.title3)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(v.titulo).font(.callout.weight(.semibold))
                        Text(v.detalhe).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    if let a = v.acao {
                        if a.tipo == .analisar && mon.analisando {
                            ProgressView().controlSize(.small)
                        } else {
                            Button(a.rotulo) { mon.executar(a.tipo) }.controlSize(.small)
                        }
                    }
                }
                Divider()
            }
            if mon.analisando, let i = mon.inicioAnalise {
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    let s = Int(ctx.date.timeIntervalSince(i))
                    Text("Analisando o disco… \(s / 60):\(String(format: "%02d", s % 60)) (leva uns 10 min, não apaga nada)")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if let r = mon.relatorio, !r.recomendacoes.isEmpty {
                Text("Da última análise").font(.headline).padding(.top, 4)
                ForEach(r.recomendacoes, id: \.self) { Text("• " + $0).font(.caption).fixedSize(horizontal: false, vertical: true) }
            }
        }
    }
}

struct AbaLimpeza: View {
    @EnvironmentObject var mon: Monitor
    var body: some View {
        let lista = mon.limpaveis
        let total = lista.filter { mon.marcados.contains($0.id) }.reduce(0) { $0 + $1.gb }
        VStack(alignment: .leading, spacing: 10) {
            Text("Só aparecem caches e restos de apps desinstalados. Tudo vai para o Lixo primeiro.")
                .font(.caption).foregroundStyle(.secondary)
            if mon.relatorio == nil {
                Button("Analisar o disco") { mon.analisar() }.disabled(mon.analisando)
            } else if lista.isEmpty {
                Text("Nada para limpar 👍  Rode a análise de novo daqui a algumas semanas.").foregroundStyle(.secondary)
            } else {
                HStack {
                    Button("Marcar tudo") { mon.marcados = Set(lista.map(\.id)) }.controlSize(.small)
                    Button("Desmarcar") { mon.marcados = [] }.controlSize(.small)
                }
                ForEach(lista) { i in
                    Toggle(isOn: Binding(get: { mon.marcados.contains(i.id) },
                                         set: { if $0 { mon.marcados.insert(i.id) } else { mon.marcados.remove(i.id) } })) {
                        HStack {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(i.nome).font(.callout).lineLimit(1)
                                Text(i.categoria == "cache" ? "cache" : "resto de app desinstalado")
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(gb(i.gb)).monospacedDigit().font(.callout)
                        }
                    }
                    .toggleStyle(.checkbox)
                }
            }
            Divider()
            HStack {
                Text(total > 0 ? "Marcado: \(gb(total))" : "Nada marcado").font(.callout.weight(.semibold))
                Spacer()
                Button("Mover para o Lixo") { mon.moverMarcadosParaLixo() }
                    .buttonStyle(.borderedProminent).disabled(total == 0)
                Button("Esvaziar o Lixo", role: .destructive) { mon.esvaziarLixo() }
            }
        }
    }
}

struct AbaEspaco: View {
    @EnvironmentObject var mon: Monitor
    @State private var aberta: String? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let r = mon.relatorio {
                let somas = Dictionary(grouping: r.itens, by: \.categoria).mapValues { $0.reduce(0) { $0 + $1.gb } }
                let maior = somas.values.max() ?? 1
                Text("Análise de \(r.geradoEm)").font(.caption).foregroundStyle(.secondary)
                ForEach(CATEGORIAS.filter { (somas[$0.id] ?? 0) > 0.05 }, id: \.id) { c in
                    VStack(alignment: .leading, spacing: 3) {
                        Button { aberta = aberta == c.id ? nil : c.id } label: {
                            HStack {
                                Image(systemName: aberta == c.id ? "chevron.down" : "chevron.right").font(.caption2)
                                Text(c.titulo).font(.callout.weight(.medium))
                                Spacer()
                                Text(gb(somas[c.id] ?? 0)).monospacedDigit().font(.callout)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        GeometryReader { geo in
                            RoundedRectangle(cornerRadius: 3).fill(c.cor)
                                .frame(width: max(3, geo.size.width * (somas[c.id] ?? 0) / maior))
                        }.frame(height: 6)
                        Text(c.sub).font(.caption2).foregroundStyle(.secondary)
                        if aberta == c.id {
                            ForEach(r.itens.filter { $0.categoria == c.id }.sorted { $0.gb > $1.gb }.prefix(10)) { i in
                                HStack(alignment: .top) {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(i.nome).font(.caption.weight(.semibold)).lineLimit(1)
                                        Text(i.nota).font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                                    }
                                    Spacer()
                                    Text(gb(i.gb)).font(.caption).monospacedDigit()
                                    if !i.caminho.isEmpty && FileManager.default.fileExists(atPath: i.caminho) {
                                        Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: i.caminho)]) } label: {
                                            Image(systemName: "magnifyingglass")
                                        }.buttonStyle(.borderless).help("Mostrar no Finder")
                                    }
                                }.padding(.leading, 14)
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
                HStack {
                    Button("Relatório completo") { NSWorkspace.shared.open(URL(fileURLWithPath: RELATORIO_HTML)) }
                    Button("Armazenamento do macOS") { mon.executar(.armazenamento) }
                }.controlSize(.small).padding(.top, 4)
            } else {
                Text("Ainda sem análise do disco.").foregroundStyle(.secondary)
                Button("Analisar agora") { mon.analisar() }.disabled(mon.analisando)
            }
        }
    }
}

struct AbaAlivio: View {
    @EnvironmentObject var mon: Monitor

    func nivel(_ n: Int, _ titulo: String, _ texto: String, _ ligado: Binding<Bool>) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Toggle("", isOn: ligado).toggleStyle(.switch).controlSize(.small).labelsHidden()
            VStack(alignment: .leading, spacing: 2) {
                Text("\(n). \(titulo)").font(.callout.weight(.semibold))
                Text(texto).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // ---- situação agora
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: mon.aliviando ? "flame.fill" : "leaf.fill")
                    .foregroundStyle(mon.aliviando ? .orange : .green).font(.title3)
                VStack(alignment: .leading, spacing: 2) {
                    Text(mon.aliviando ? "Mac apertado: \(mon.motivoAperto)" : "Tudo normal")
                        .font(.callout.weight(.semibold))
                    Text("Entra em ação quando o processador passa de 90% em média por 3 minutos ou a memória fica em pressão alta. Agora: CPU \(Int(mon.cpuMedia.rounded()))% (média), memória \(mon.m.pressao == 1 ? "normal" : mon.m.pressao == 2 ? "alta" : "crítica").")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill((mon.aliviando ? Color.orange : Color.green).opacity(0.1)))

            if let s = mon.sugestaoFechar, let c = s.caminhoApp {
                HStack {
                    Text("Quem mais pesa: **\(s.nome)** (\(s.ramMB >= 1024 ? String(format: "%.1f GB", s.ramMB / 1024) : "\(Int(s.ramMB)) MB"))")
                        .font(.callout)
                    Spacer()
                    Button("Fechar") { mon.fecharCaminho(c, origem: "pelo painel") }.controlSize(.small)
                }
            }
            if !mon.reduzidos.isEmpty {
                HStack {
                    Text("\(mon.reduzidos.count) app(s) com prioridade reduzida agora").font(.callout)
                    Spacer()
                    Button("Devolver agora") { mon.devolverTudo("você pediu") }.controlSize(.small)
                }
            }

            Divider()
            nivel(1, "Aviso inteligente",
                  "Manda uma notificação dizendo quem mais pesa, com um botão para fechar. Você decide. (No máximo 1 aviso a cada 10 min.)",
                  $mon.alivioAviso)
            Button("Testar aviso agora") { mon.avisar(motivo: "teste", teste: true) }
                .controlSize(.small).padding(.leading, 44)

            nivel(2, "Prioridade automática",
                  "Apps em segundo plano passam a ceder a vez para o que você está usando. Não fecha nada. A prioridade volta ao normal quando o Mac aliviar, quando você abrir o app ou se você desligar esta opção.",
                  $mon.alivioPrioridade)

            nivel(3, "Fechar automático",
                  "Fecha sozinho, um por vez, os apps que você marcar abaixo, se estiverem sem uso. O app pergunta antes se tiver algo sem salvar.",
                  $mon.alivioFechar)
            VStack(alignment: .leading, spacing: 6) {
                Stepper("Sem uso há pelo menos \(mon.minutosOcioso) min", value: $mon.minutosOcioso, in: 5...120, step: 5)
                    .font(.caption)
                ForEach(mon.appsParaLista, id: \.caminho) { a in
                    Toggle(isOn: Binding(get: { mon.listaFechar.contains(a.caminho) },
                                         set: { if $0 { mon.listaFechar.append(a.caminho) } else { mon.listaFechar.removeAll { $0 == a.caminho } } })) {
                        HStack(spacing: 6) {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: a.caminho)).resizable().frame(width: 16, height: 16)
                            Text(a.nome).font(.callout)
                        }
                    }.toggleStyle(.checkbox)
                }
            }
            .padding(.leading, 44)
            .disabled(!mon.alivioFechar).opacity(mon.alivioFechar ? 1 : 0.45)

            Text("Nunca mexe em: Logic, MainStage, GarageBand, REAPER, Waves, IK, Native Instruments, Ableton, Finder e no Claude.")
                .font(.caption2).foregroundStyle(.secondary)

            Divider()
            HStack {
                Text("Histórico").font(.headline)
                Spacer()
                if !mon.historico.isEmpty {
                    Button("Limpar") { mon.historico = []; UserDefaults.standard.set([String](), forKey: "historicoAlivio") }
                        .controlSize(.small)
                }
            }
            if mon.historico.isEmpty {
                Text("Nada aconteceu ainda.").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(Array(mon.historico.prefix(25).enumerated()), id: \.offset) { _, h in
                Text(h).font(.caption).monospacedDigit().fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct Painel: View {
    @EnvironmentObject var mon: Monitor
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: mon.estadoGeral.icone).foregroundStyle(mon.estadoGeral.cor)
                Text("Mac Limpeza").font(.title3.weight(.semibold))
                Spacer()
                Text(mon.m.ligadoHoras < 24 ? "ligado há \(Int(mon.m.ligadoHoras)) h" : "ligado há \(Int(mon.m.ligadoHoras / 24)) d")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Picker("", selection: $mon.aba) {
                Text("Agora").tag(0)
                Text("Verificações").tag(1)
                Text("Limpeza").tag(2)
                Text("Espaço").tag(3)
                Text("Alívio").tag(4)
            }
            .pickerStyle(.segmented).labelsHidden()

            ScrollView {
                Group {
                    switch mon.aba {
                    case 0: AbaAgora()
                    case 1: AbaVerificacoes()
                    case 2: AbaLimpeza()
                    case 3: AbaEspaco()
                    default: AbaAlivio()
                    }
                }
                .padding(.vertical, 4).padding(.trailing, 6)
            }
            .frame(height: 430)

            if let msg = mon.mensagem {
                HStack(alignment: .top) {
                    Image(systemName: "info.circle")
                    Text(msg).font(.caption).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button { mon.mensagem = nil } label: { Image(systemName: "xmark") }.buttonStyle(.borderless)
                }
                .padding(8).background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.12)))
            }
            Divider()
            HStack {
                Toggle("Abrir ao ligar o Mac", isOn: Binding(get: { mon.abreAoLigar }, set: { mon.abreAoLigar = $0 }))
                    .toggleStyle(.checkbox).font(.caption)
                Spacer()
                Button("Monitor de Atividade") { mon.executar(.monitor) }.controlSize(.small)
                Button("Sair") { NSApp.terminate(nil) }.controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: 480)
    }
}

/// Bateria com a porcentagem dentro. Na parte cheia o número fica vazado; na parte vazia, sólido.
struct IconeBateria: View {
    let pct: Int
    let tomada: Bool
    let w: CGFloat = 31, h: CGFloat = 14.5

    var numero: some View {
        Text("\(pct)")
            .font(.system(size: pct >= 100 ? 9 : 10, weight: .heavy, design: .rounded))
            .monospacedDigit()
            .frame(width: w, height: h)
    }

    var body: some View {
        let interno = w - 4
        let cheio = max(2, interno * CGFloat(min(max(pct, 0), 100)) / 100)
        HStack(spacing: 1) {
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 4.2).strokeBorder(lineWidth: 1.2).opacity(0.55)
                    .frame(width: w, height: h)
                // parte cheia, com o número recortado
                ZStack {
                    RoundedRectangle(cornerRadius: 2.4).frame(width: cheio, height: h - 4)
                        .padding(.leading, 2).frame(width: w, height: h, alignment: .leading)
                    numero.blendMode(.destinationOut)
                }
                .compositingGroup()
                // número sólido só sobre a parte vazia
                numero
                    .mask(HStack(spacing: 0) { Color.clear.frame(width: 2 + cheio); Color.black })
            }
            .frame(width: w, height: h, alignment: .leading)
            RoundedRectangle(cornerRadius: 1).frame(width: 1.8, height: 5).opacity(0.55)
            if tomada {
                Image(systemName: "bolt.fill").font(.system(size: 9, weight: .bold)).padding(.leading, 1)
            }
        }
    }
}

/// Rótulo da barra no estilo do Stats: legenda pequena em cima, valor embaixo.
struct RotuloBarra: View {
    let cpu: String, cpuNivel: Double
    let ram: String, ramNivel: Double
    let livre: String, discoNivel: Double
    var bat: String? = nil, batNivel: Double = 0, batTomada = false
    let alerta: Bool

    /// Barrinha vertical de nível + legenda pequena em cima + valor embaixo.
    func bloco(_ legenda: String, _ valor: String, nivel: Double, largura: CGFloat, raio: Bool = false) -> some View {
        HStack(spacing: 4) {
            ZStack(alignment: .bottom) {
                Capsule().opacity(0.28)
                Capsule().frame(height: max(2.5, 17 * min(max(nivel, 0), 1)))
            }
            .frame(width: 3.5, height: 17)
            VStack(alignment: .leading, spacing: -1.5) {
                HStack(spacing: 1.5) {
                    Text(legenda).font(.system(size: 7, weight: .bold)).kerning(0.4)
                    if raio { Image(systemName: "bolt.fill").font(.system(size: 6.5, weight: .bold)) }
                }.opacity(0.75)
                Text(valor).font(.system(size: 12, weight: .medium, design: .rounded)).monospacedDigit()
            }
            .frame(width: largura, alignment: .leading)
        }
    }

    var body: some View {
        HStack(spacing: 9) {
            if alerta {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11, weight: .semibold))
            }
            bloco("CPU", cpu, nivel: cpuNivel, largura: 30)
            bloco("RAM", ram, nivel: ramNivel, largura: 42)
            bloco("LIVRE", livre, nivel: discoNivel, largura: 38)
            if bat != nil {
                IconeBateria(pct: Int((batNivel * 100).rounded()), tomada: batTomada)
            }
        }
        .foregroundStyle(.black)
        .padding(.horizontal, 1)
        .frame(height: 22)
    }
}

@main
struct MacLimpezaApp: App {
    @StateObject private var mon = Monitor()
    var body: some Scene {
        MenuBarExtra {
            Painel().environmentObject(mon)
        } label: {
            Image(nsImage: mon.imagemBarra)
        }
        .menuBarExtraStyle(.window)
    }
}
