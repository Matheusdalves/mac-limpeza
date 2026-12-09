#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
Mac Limpeza — analisa o que ocupa o disco, a RAM e a CPU e ajuda a limpar com segurança.

Comandos:
  analisar               Gera relatorio.html (só leitura, não apaga nada) e abre no navegador.
  limpar                 Mostra o que seria limpo (caches). Não apaga nada.
  limpar --executar      Pergunta item por item e move para o Lixo o que você confirmar.
  limpar --executar --restos   Inclui também restos de apps desinstalados.
  monitorar              Checa espaço livre e memória; manda notificação se estiver ruim.
  instalar-agendamento   Faz o 'monitorar' rodar sozinho todo dia (launchd).
  remover-agendamento    Desfaz o agendamento.

Os relatórios ficam em ~/Library/Application Support/MacLimpeza.
"""
import datetime
import html
import json
import os
import plistlib
import re
import shutil
import subprocess
import sys

HOME = os.path.expanduser("~")
AQUI = os.path.dirname(os.path.abspath(__file__))
# Onde salvar os relatórios: o app passa MACLIMPEZA_DADOS; rodando à mão, usa a mesma pasta do app.
DADOS = os.environ.get("MACLIMPEZA_DADOS") or os.path.join(HOME, "Library/Application Support/MacLimpeza")
os.makedirs(DADOS, exist_ok=True)
RELATORIO_HTML = os.path.join(DADOS, "relatorio.html")
RELATORIO_JSON = os.path.join(DADOS, "relatorio.json")
LIMITE_LIVRE_GB = 15  # abaixo disso o Mac começa a sofrer
AGENT_LABEL = "com.maclimpeza.monitor"
AGENT_PLIST = os.path.join(HOME, "Library/LaunchAgents", AGENT_LABEL + ".plist")

# ---------------------------------------------------------------- utilidades

def sh(cmd, timeout=None):
    try:
        r = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout)
        return r.stdout
    except Exception:
        return ""


def tamanho_kb(caminho):
    """Tamanho real em disco (KB) via du; 0 se não der para ler."""
    out = sh(["du", "-xsk", caminho])
    try:
        return int(out.split()[0])
    except Exception:
        return 0


def fmt(kb):
    b = kb * 1024.0
    for u in ["B", "KB", "MB", "GB", "TB"]:
        if b < 1024 or u == "TB":
            return ("%.0f %s" % (b, u)) if u in ("B", "KB", "MB") else ("%.1f %s" % (b, u))
        b /= 1024.0


def norm(s):
    return re.sub(r"[^a-z0-9]", "", s.lower())


def filhos(pasta):
    try:
        return [os.path.join(pasta, n) for n in sorted(os.listdir(pasta)) if n not in (".DS_Store", ".localized")]
    except Exception:
        return []


def progresso(msg):
    print("  • " + msg, flush=True)

# ---------------------------------------------------------------- apps instalados

def apps_instalados():
    apps = []
    pastas = ["/Applications", os.path.join(HOME, "Applications"), "/Applications/Utilities"]
    candidatos = []
    for pasta in pastas:
        for p in filhos(pasta):
            if p.endswith(".app"):
                candidatos.append(p)
            elif os.path.isdir(p) and not p.endswith("/Utilities"):
                # apps guardados em subpastas (ex.: /Applications/Waves/Applications V17/GTR.app)
                candidatos += [q for q in filhos(p) if q.endswith(".app")]
    vistos = set()
    for p in candidatos:
        if p in vistos:
            continue
        vistos.add(p)
        info = {}
        try:
            with open(os.path.join(p, "Contents/Info.plist"), "rb") as f:
                info = plistlib.load(f)
        except Exception:
            pass
        bid = info.get("CFBundleIdentifier", "") or ""
        nome = os.path.basename(p)[:-4]
        usado = sh(["mdls", "-raw", "-name", "kMDItemLastUsedDate", p]).strip()
        usado = usado[:10] if usado and usado != "(null)" else ""
        apps.append({
            "nome": nome, "caminho": p, "bundle": bid,
            "apple": bid.startswith("com.apple."),
            "ultimo_uso": usado,
            "em_pasta": os.path.dirname(p) not in pastas,
        })
    return apps


def tokens_apps(apps):
    toks = set()
    for a in apps:
        n = norm(a["nome"])
        if len(n) >= 4:
            toks.add(n)
        partes = [x for x in a["bundle"].lower().split(".") if x]
        for x in partes[1:3]:  # fabricante e produto: com.<fabricante>.<produto>
            x = norm(x)
            if len(x) >= 4 and x not in ("apple", "macos", "client", "desktop", "app", "mac"):
                toks.add(x)
        for palavra in re.split(r"[\s\-_]+", a["nome"]):
            w = norm(palavra)
            if len(w) >= 5:
                toks.add(w)
    return toks


def pertence_a_app(nome_pasta, toks, bundles):
    n = norm(nome_pasta)
    if not n:
        return False
    low = nome_pasta.lower()
    for b in bundles:
        if b and (low == b or low.endswith("." + b) or b in low):
            return True
    for t in toks:
        if t in n or (len(n) >= 4 and n in t):
            return True
    return False

# ---------------------------------------------------------------- regras

APPLE_DADOS = {
    "addressbook", "callhistorydb", "callhistorytransactions", "clouddocs", "crashreporter",
    "dock", "fileprovider", "icloud", "knowledge", "syncservices", "animoji", "accountsd",
    "differentialprivacy", "coreparsec", "familysettings", "homeenergyd", "networkserviceproxy",
    "quicklook", "siri", "voicetrigger", "photos", "stickers", "facetime", "systemmigration",
    "contextstoreagent", "bluetooth", "mobilesync", "apple", "audiounitcache", "applemultitouch",
    "commerce", "contacts", "maps", "spotlight", "shortcuts", "weather", "videoconference",
    "locationaccessstored", "dmd", "identityservices", "appstore",
}
PROTEGIDOS = {
    "dortania": "OpenCore Legacy Patcher: o Mac liga por ele. NÃO apague.",
    "opencore": "OpenCore Legacy Patcher: o Mac liga por ele. NÃO apague.",
    "keychains": "Senhas do Mac. NÃO apague.",
    "mobilesync": "Backups de iPhone/iPad. Apague pelo Finder (aparelho → Gerenciar Backups) se não precisar.",
    "maclimpeza": "O próprio Mac Limpeza.",
}
FABRICANTES_AUDIO = [
    "xln", "nativeinstruments", "avid", "celemony", "melodyne", "waves", "ikmultimedia", "ableton",
    "izotope", "fabfilter", "arturia", "spectrasonics", "toontrack", "slatedigital", "pluginalliance",
    "universalaudio", "softube", "soundtoys", "eventide", "steinberg", "presonus", "positivegrid",
    "line6", "neuraldsp", "tonex", "amplitube", "kontakt", "addictive", "musescore", "muse",
]
# Apps da Apple que vêm da App Store e podem ser desinstalados
APPLE_REMOVIVEIS = {"logic pro", "logic pro x", "garageband", "imovie", "keynote", "pages", "numbers",
                    "mainstage", "final cut pro", "xcode", "compressor", "motion"}


def eh_audio(nome):
    n = norm(nome)
    return any(f in n for f in FABRICANTES_AUDIO)


def regra_protegida(nome):
    n = norm(nome)
    for k, v in PROTEGIDOS.items():
        if k in n:
            return v
    return None


def eh_apple(nome):
    low = nome.lower()
    return low.startswith("com.apple") or low.startswith("group.com.apple") or norm(nome) in APPLE_DADOS

# ---------------------------------------------------------------- análise

def item(cat, nome, caminho, kb, nota, apagavel):
    return {"categoria": cat, "nome": nome, "caminho": caminho, "kb": kb, "nota": nota, "apagavel": apagavel}


def analisar_disco(apps):
    itens = []
    toks = tokens_apps(apps)
    bundles = set(a["bundle"].lower() for a in apps if a["bundle"])

    # ---- volumes do sistema
    progresso("volumes do sistema")
    out = sh(["diskutil", "apfs", "list"])
    for nome, consumido in re.findall(r"Name:\s+(.+?)\s*\(.*?\)\s*\n.*?Capacity Consumed:\s+(\d+) B", out, re.S):
        if "Dados" in nome or "Data" in nome:
            continue
        itens.append(item("sistema", "Volume: " + nome.strip(), "", int(consumido) // 1024,
                          "Parte do macOS (sistema, recuperação, inicialização). Não dá para apagar.", False))

    # ---- pastas dentro de Aplicativos (ex.: /Applications/Waves) entram inteiras
    progresso("aplicativos (%d)" % len(apps))
    for p in filhos("/Applications"):
        if p.endswith(".app") or not os.path.isdir(p) or p.endswith("/Utilities"):
            continue
        kb = tamanho_kb(p)
        nome = os.path.basename(p)
        if eh_audio(nome):
            itens.append(item("audio", nome + " (pasta em Aplicativos)", p, kb,
                              "Plugins/apps de áudio. Remova pelo instalador do fabricante (Waves Central, Native Access, IK Product Manager).", False))
        else:
            itens.append(item("app", nome + " (pasta em Aplicativos)", p, kb,
                              "Pasta com apps. Pode desinstalar e reinstalar depois.", True))
    for a in apps:
        if a.get("em_pasta"):
            continue
        kb = tamanho_kb(a["caminho"])
        uso = (" Último uso: " + a["ultimo_uso"] + ".") if a["ultimo_uso"] else " Sem registro de uso."
        if a["apple"] and a["nome"].lower() in APPLE_REMOVIVEIS:
            itens.append(item("app", a["nome"], a["caminho"], kb,
                              "App da Apple (App Store). Pode apagar e baixar de novo na App Store." + uso, True))
        elif a["apple"]:
            itens.append(item("sistema", a["nome"], a["caminho"], kb, "App da Apple." + uso, False))
        elif "opencore" in a["nome"].lower():
            itens.append(item("protegido", a["nome"], a["caminho"], kb, PROTEGIDOS["opencore"], False))
        else:
            itens.append(item("app", a["nome"], a["caminho"], kb,
                              "App que você instalou. Pode desinstalar e reinstalar depois." + uso, True))

    # ---- caches (seguros)
    progresso("caches")
    for base in [os.path.join(HOME, "Library/Caches"), os.path.join(HOME, ".cache"), "/Library/Caches"]:
        for p in filhos(base):
            kb = tamanho_kb(p)
            if kb < 10 * 1024:
                continue
            nome = os.path.basename(p)
            if eh_apple(nome):
                nota = "Cache do macOS. Pode apagar, mas o sistema recria rápido; ganho pequeno."
            else:
                nota = "Cache. Seguro apagar: o app recria quando precisar."
            itens.append(item("cache", nome, p, kb, nota, True))
    # cache do atualizador do Google (instaladores antigos)
    p = os.path.join(HOME, "Library/Application Support/Google/GoogleUpdater/crx_cache")
    kb = tamanho_kb(p) if os.path.exists(p) else 0
    if kb > 10 * 1024:
        itens.append(item("cache", "Instaladores antigos do Google Updater", p, kb,
                          "Cache do atualizador do Chrome. Seguro apagar.", True))

    # ---- dados de apps (usuário e sistema)
    progresso("dados de apps")
    bases = [
        (os.path.join(HOME, "Library/Application Support"), "dados"),
        (os.path.join(HOME, "Library/Group Containers"), "dados"),
        (os.path.join(HOME, "Library/Containers"), "dados"),
        ("/Library/Application Support", "dados"),
        ("/Library/Audio", "audio"),
        ("/Library/Developer", "dev"),
    ]
    for base, tipo in bases:
        for p in filhos(base):
            kb = tamanho_kb(p)
            if kb < 50 * 1024:
                continue
            nome = os.path.basename(p)
            prot = regra_protegida(nome)
            if prot:
                itens.append(item("protegido", nome, p, kb, prot, False))
            elif nome == "Claude" and "Application Support" in base:
                itens.append(item("protegido", nome, p, kb,
                                  "Dados do app Claude (inclui a máquina virtual de ~11 GB). O app baixa de novo se apagar; não mexa com ele aberto.", False))
            elif tipo == "audio" or eh_audio(nome):
                itens.append(item("audio", nome, p, kb,
                                  "Plugins/sons de áudio. Remova pelo instalador do fabricante (Waves Central, Native Access, IK Product Manager).", False))
            elif tipo == "dev":
                itens.append(item("dev", nome, p, kb,
                                  "Ferramentas de desenvolvedor (Xcode Command Line Tools). Necessárias para programar.", False))
            elif eh_apple(nome):
                itens.append(item("sistema", nome, p, kb, "Dados do macOS. Não apague.", False))
            elif pertence_a_app(nome, toks, bundles):
                itens.append(item("dados_app", nome, p, kb,
                                  "Dados de um app instalado (configurações, conteúdo offline). Some ao desinstalar o app; reinstalar recria.", False))
            else:
                itens.append(item("resto", nome, p, kb,
                                  "Parece resto de app que não está mais instalado. Confira o nome antes de apagar.", True))

    # ---- ferramentas de dev escondidas na pasta pessoal
    progresso("pastas escondidas")
    for p in filhos(HOME):
        nome = os.path.basename(p)
        if not nome.startswith(".") or nome in (".Trash", ".cache") or not os.path.isdir(p):
            continue
        kb = tamanho_kb(p)
        if kb < 50 * 1024:
            continue
        itens.append(item("dev", nome, p, kb,
                          "Pasta escondida de ferramenta (Node, Codex, etc.). Apague só se não usa a ferramenta.", False))

    # ---- seus arquivos
    progresso("seus arquivos")
    for pasta in ["Downloads", "Desktop", "Documents", "Movies", "Music", "Pictures"]:
        p = os.path.join(HOME, pasta)
        if not os.path.isdir(p):
            continue
        for f in filhos(p):
            kb = tamanho_kb(f)
            if kb < 100 * 1024:
                continue
            itens.append(item("seus", pasta + "/" + os.path.basename(f), f, kb,
                              "Arquivo/pasta seu. Você decide: apagar ou mover para HD externo/nuvem.", False))

    # ---- sistema (estimativa)
    for p, nota in [("/private/var/vm", "Memória virtual (swap) e hibernação. O macOS gerencia sozinho."),
                    ("/private/var/folders", "Arquivos temporários do sistema. Reiniciar limpa boa parte.")]:
        kb = tamanho_kb(p)
        if kb:
            itens.append(item("sistema", p, p, kb, nota, False))

    # ---- o que sobra em cada pasta grande (muitos arquivos pequenos)
    progresso("totais por pasta")
    medido = 0
    for base, cat, nota in [
        (HOME, "outros", "Muitos arquivos pequenos (preferências, bancos de dados de apps, e-mails, fotos pequenas). Não compensa mexer item por item."),
        ("/Library", "sistema", "Arquivos pequenos de sistema e drivers. Não mexa."),
        ("/Applications", "app", "Outros apps pequenos."),
        ("/private/var", "sistema", "Bancos de dados e logs do macOS. Não mexa."),
        ("/usr/local", "dev", "Programas de linha de comando (Homebrew etc.)."),
    ]:
        total_base = tamanho_kb(base)
        medido += total_base
        listado = sum(i["kb"] for i in itens if i["caminho"].startswith(base.rstrip("/") + "/"))
        resto_kb = total_base - listado
        if resto_kb > 200 * 1024:
            itens.append(item(cat, "Outros itens pequenos em " + base, base, resto_kb, nota, False))

    # ---- parte invisível: pastas que o macOS esconde (Mensagens, Mail, Safari, Spotlight...)
    st = os.statvfs("/System/Volumes/Data")
    usado_container = (st.f_blocks - st.f_bavail) * st.f_frsize // 1024
    volumes = sum(i["kb"] for i in itens if i["nome"].startswith("Volume: "))
    oculto = usado_container - volumes - medido
    if oculto > 1024 * 1024:
        itens.append(item("oculto", "Dados protegidos do macOS (invisíveis para programas)", "", oculto,
                          "Mensagens, Mail, Safari, índice do Spotlight e versões de documentos. O macOS bloqueia a "
                          "medição dessas pastas. Veja em Ajustes do Sistema → Geral → Armazenamento.", False))

    return itens


def analisar_memoria():
    progresso("memória e processos")
    total = int(sh(["sysctl", "-n", "hw.memsize"]).strip() or 0) // 1024
    swap = sh(["sysctl", "-n", "vm.swapusage"]).strip()
    pressao = ""
    m = re.search(r"free percentage:\s*(\d+)%", sh(["memory_pressure"], timeout=20))
    if m:
        pressao = m.group(1)
    carga = sh(["sysctl", "-n", "vm.loadavg"]).strip().strip("{} ")
    ncpu = sh(["sysctl", "-n", "hw.ncpu"]).strip()
    boot = sh(["sysctl", "-n", "kern.boottime"])
    m = re.search(r"sec = (\d+)", boot)
    dias = (datetime.datetime.now() - datetime.datetime.fromtimestamp(int(m.group(1)))).days if m else None

    grupos = {}
    for linha in sh(["ps", "-Axo", "rss=,pcpu=,comm="]).splitlines():
        partes = linha.strip().split(None, 2)
        if len(partes) < 3:
            continue
        rss, cpu, cmd = partes
        m = re.search(r"/([^/]+)\.app/", cmd)
        nome = m.group(1) if m else os.path.basename(cmd)
        for sufixo in (" Helper (Renderer)", " Helper (GPU)", " Helper (Plugin)", " Helper"):
            if nome.endswith(sufixo):
                nome = nome[: -len(sufixo)]
        g = grupos.setdefault(nome, {"nome": nome, "kb": 0, "cpu": 0.0, "n": 0})
        try:
            g["kb"] += int(rss)
            g["cpu"] += float(cpu)
        except ValueError:
            pass
        g["n"] += 1
    procs = sorted(grupos.values(), key=lambda g: -g["kb"])[:15]
    cpu_top = sorted(grupos.values(), key=lambda g: -g["cpu"])[:10]

    # agentes em segundo plano (não-Apple)
    rodando = sh(["ps", "-Axo", "comm="])
    agentes = []
    for base, tipo in [("/Library/LaunchAgents", "Agente (todos os usuários)"),
                       ("/Library/LaunchDaemons", "Serviço do sistema (root)"),
                       (os.path.join(HOME, "Library/LaunchAgents"), "Agente (seu usuário)")]:
        for p in filhos(base):
            if not p.endswith(".plist") or os.path.basename(p).startswith("com.apple."):
                continue
            prog = ""
            try:
                with open(p, "rb") as f:
                    d = plistlib.load(f)
                prog = d.get("Program") or (d.get("ProgramArguments") or [""])[0]
            except Exception:
                pass
            ativo = bool(prog) and prog in rodando
            agentes.append({"arquivo": p, "nome": os.path.basename(p)[:-6], "tipo": tipo,
                            "programa": prog, "rodando": ativo})

    return {"ram_total_kb": total, "swap": swap, "livre_pct": pressao, "carga": carga,
            "ncpu": ncpu, "dias_ligado": dias, "processos": procs, "cpu_top": cpu_top,
            "agentes": agentes}


def espaco_disco():
    st = os.statvfs("/System/Volumes/Data")
    livre = st.f_bavail * st.f_frsize // 1024
    total = st.f_blocks * st.f_frsize // 1024
    return total, livre

# ---------------------------------------------------------------- relatório

CATS = [
    ("cache", "Caches e lixo", "Seguro apagar", "#2e9d5b"),
    ("resto", "Restos de apps desinstalados", "Provavelmente pode apagar", "#3a7bd5"),
    ("app", "Apps que você instalou", "Pode desinstalar (e reinstalar depois)", "#8a5cd0"),
    ("audio", "Plugins e bibliotecas de áudio", "Remover pelo instalador do fabricante", "#c77d1a"),
    ("dados_app", "Dados de apps instalados", "Somem ao desinstalar o app", "#b0569b"),
    ("seus", "Seus arquivos", "Você decide", "#5f6b7a"),
    ("dev", "Ferramentas de desenvolvedor", "Só se não usar", "#6b8e23"),
    ("protegido", "Protegidos", "NÃO apagar", "#c0392b"),
    ("outros", "Vários arquivos pequenos", "Não compensa mexer", "#a3acb9"),
    ("oculto", "Parte oculta do sistema", "Mensagens, Mail, Spotlight…", "#34495e"),
    ("sistema", "Sistema (macOS)", "Não dá para apagar", "#7f8c8d"),
]


def recomendacoes(itens, mem, total, livre):
    rec = []
    soma = lambda c: sum(i["kb"] for i in itens if i["categoria"] == c)
    livre_gb = livre / 1024 / 1024
    if livre_gb < LIMITE_LIVRE_GB:
        rec.append("Disco com só %.1f GB livres. O ideal é ter pelo menos %d GB. Esta é a causa nº 1 de lentidão." % (livre_gb, LIMITE_LIVRE_GB))
    if soma("cache") > 1024 * 1024:
        rec.append("Caches somam %s: rode a limpeza de caches (seguro, vai para o Lixo)." % fmt(soma("cache")))
    if soma("resto") > 200 * 1024:
        rec.append("Restos de apps desinstalados somam %s: confira a lista e apague o que reconhecer." % fmt(soma("resto")))
    limite = (datetime.date.today() - datetime.timedelta(days=90)).strftime("%Y-%m-%d")
    velhos = []
    for i in itens:
        if i["categoria"] != "app" or i["kb"] < 300 * 1024:
            continue
        m = re.search(r"Último uso: (\d{4}-\d\d-\d\d)", i["nota"])
        if "Sem registro" in i["nota"] or (m and m.group(1) < limite):
            velhos.append(i)
    if velhos:
        rec.append("Apps grandes sem uso nos últimos 3 meses: " + ", ".join("%s (%s)" % (i["nome"], fmt(i["kb"])) for i in sorted(velhos, key=lambda x: -x["kb"])[:6]) + ".")
    if soma("audio") > 2 * 1024 * 1024:
        rec.append("Plugins de áudio ocupam %s. Desinstale os que não usa pelo instalador de cada fabricante." % fmt(soma("audio")))
    if mem["dias_ligado"] and mem["dias_ligado"] >= 5:
        rec.append("Mac ligado há %d dias sem reiniciar. Reinicie pelo menos 1x por semana." % mem["dias_ligado"])
    if len(mem["agentes"]) >= 5:
        rec.append("%d programas de terceiros configurados para rodar em segundo plano. Cada um gasta RAM: veja a seção 'Segundo plano'." % len(mem["agentes"]))
    if mem["ram_total_kb"] and mem["ram_total_kb"] <= 8 * 1024 * 1024:
        rec.append("Seu Mac tem 8 GB de RAM: evite manter Chrome, Claude, WhatsApp e Spotify abertos ao mesmo tempo.")
    return rec


def gerar_html(dados):
    itens = dados["itens"]
    mem = dados["memoria"]
    total, livre = dados["disco_total_kb"], dados["disco_livre_kb"]
    e = html.escape

    somas = {c[0]: sum(i["kb"] for i in itens if i["categoria"] == c[0]) for c in CATS}
    barra = ""
    for cid, titulo, _, cor in CATS:
        if somas[cid]:
            barra += '<div title="%s: %s" style="width:%.2f%%;background:%s"></div>' % (e(titulo), fmt(somas[cid]), 100.0 * somas[cid] / total, cor)
    barra += '<div title="Livre: %s" style="width:%.2f%%;background:#e6e9ee"></div>' % (fmt(livre), 100.0 * livre / total)

    legenda = "".join(
        '<div class="leg"><span style="background:%s"></span><b>%s</b> %s<br><small>%s</small></div>' % (cor, e(t), fmt(somas[c]), e(s))
        for c, t, s, cor in CATS if somas[c])

    secoes = ""
    for cid, titulo, sub, cor in CATS:
        lst = sorted([i for i in itens if i["categoria"] == cid], key=lambda x: -x["kb"])
        if not lst:
            continue
        linhas = "".join(
            '<tr><td class="n">%s<div class="p">%s</div></td><td class="s">%s</td><td>%s</td></tr>'
            % (e(i["nome"]), e(i["caminho"]), fmt(i["kb"]), e(i["nota"])) for i in lst)
        secoes += ('<section><h2><span class="dot" style="background:%s"></span>%s <em>%s</em></h2>'
                   '<p class="sub">%s</p><table><tr><th>Item</th><th>Tamanho</th><th>O que é / o que fazer</th></tr>%s</table></section>'
                   % (cor, e(titulo), fmt(somas[cid]), e(sub), linhas))

    procs = "".join('<tr><td class="n">%s</td><td class="s">%s</td><td class="s">%.0f%%</td><td>%d</td></tr>'
                    % (e(p["nome"]), fmt(p["kb"]), p["cpu"], p["n"]) for p in mem["processos"])
    agentes = "".join('<tr><td class="n">%s<div class="p">%s</div></td><td>%s</td><td>%s</td></tr>'
                      % (e(a["nome"]), e(a["arquivo"]), e(a["tipo"]), "Rodando agora" if a["rodando"] else "Parado")
                      for a in mem["agentes"])
    rec = "".join("<li>%s</li>" % e(r) for r in dados["recomendacoes"])

    return """<!DOCTYPE html><html lang="pt-BR"><head><meta charset="utf-8">
<title>Mac Limpeza — Relatório</title>
<style>
body{font:15px/1.5 -apple-system,BlinkMacSystemFont,sans-serif;margin:0;background:#f5f6f8;color:#1d2330}
main{max-width:1100px;margin:0 auto;padding:32px 24px 80px}
h1{font-size:28px;margin:0 0 4px} h2{font-size:19px;margin:0 0 2px;display:flex;align-items:center;gap:10px}
h2 em{font-style:normal;color:#5f6b7a;font-weight:500;margin-left:auto}
.dot{width:12px;height:12px;border-radius:3px;display:inline-block}
.sub{color:#5f6b7a;margin:0 0 12px}
.meta{color:#5f6b7a;margin-bottom:24px}
.card,section{background:#fff;border-radius:12px;padding:20px 24px;margin-bottom:20px;box-shadow:0 1px 2px rgba(0,0,0,.06)}
.bar{display:flex;height:28px;border-radius:8px;overflow:hidden;margin:12px 0 16px}
.legs{display:grid;grid-template-columns:repeat(auto-fill,minmax(230px,1fr));gap:10px}
.leg span{display:inline-block;width:10px;height:10px;border-radius:2px;margin-right:6px}
.leg small{color:#5f6b7a}
.kpis{display:grid;grid-template-columns:repeat(auto-fill,minmax(170px,1fr));gap:12px}
.kpi{background:#f5f6f8;border-radius:10px;padding:12px 14px}.kpi b{display:block;font-size:22px}
.kpi small{color:#5f6b7a}
table{width:100%%;border-collapse:collapse;font-size:14px}
th{text-align:left;color:#5f6b7a;font-weight:500;border-bottom:1px solid #e6e9ee;padding:6px 8px}
td{border-bottom:1px solid #f0f2f5;padding:8px;vertical-align:top}
td.s{white-space:nowrap;font-variant-numeric:tabular-nums;text-align:right;width:90px}
td.n{font-weight:600;width:34%%}.p{font-weight:400;color:#8a94a3;font-size:12px;word-break:break-all}
ol li{margin-bottom:6px}
</style></head><body><main>
<h1>Mac Limpeza — Relatório</h1>
<div class="meta">Gerado em %s · Nada foi apagado para gerar este relatório.</div>
<div class="card"><h2>Disco</h2><div class="bar">%s</div><div class="legs">%s</div></div>
<div class="card"><h2>Situação agora</h2><div class="kpis">
<div class="kpi"><small>Espaço livre</small><b>%s</b><small>de %s (ideal: %d GB+)</small></div>
<div class="kpi"><small>RAM</small><b>%s</b><small>memória livre: %s%%</small></div>
<div class="kpi"><small>Swap</small><b style="font-size:15px">%s</b></div>
<div class="kpi"><small>Carga da CPU (1/5/15 min)</small><b style="font-size:17px">%s</b><small>normal: até %s</small></div>
<div class="kpi"><small>Ligado há</small><b>%s dias</b><small>reinicie 1x por semana</small></div>
</div></div>
<div class="card"><h2>O que fazer, em ordem</h2><ol>%s</ol></div>
%s
<section><h2>Apps usando mais RAM agora</h2><p class="sub">Somando todos os processos de cada app.</p>
<table><tr><th>App</th><th>RAM</th><th>CPU</th><th>Processos</th></tr>%s</table></section>
<section><h2>Segundo plano (inicia sozinho)</h2><p class="sub">Para desligar: Ajustes do Sistema → Geral → Itens de Início → "Permitir em segundo plano".</p>
<table><tr><th>Item</th><th>Tipo</th><th>Estado</th></tr>%s</table></section>
</main></body></html>""" % (
        e(dados["gerado_em"]), barra, legenda,
        fmt(livre), fmt(total), LIMITE_LIVRE_GB,
        fmt(mem["ram_total_kb"]), e(mem["livre_pct"] or "?"), e(mem["swap"]),
        e(mem["carga"]), e(mem["ncpu"]), e(str(mem["dias_ligado"])),
        rec, secoes, procs, agentes)


def cmd_analisar(abrir=True):
    print("Analisando o Mac (só leitura, pode levar alguns minutos)...")
    apps = apps_instalados()
    itens = analisar_disco(apps)
    mem = analisar_memoria()
    total, livre = espaco_disco()
    dados = {
        "gerado_em": datetime.datetime.now().strftime("%d/%m/%Y %H:%M"),
        "disco_total_kb": total, "disco_livre_kb": livre,
        "itens": itens, "memoria": mem,
    }
    dados["recomendacoes"] = recomendacoes(itens, mem, total, livre)
    tmp = RELATORIO_JSON + ".tmp"
    with open(tmp, "w") as f:
        json.dump(dados, f, ensure_ascii=False, indent=1)
    os.replace(tmp, RELATORIO_JSON)
    with open(RELATORIO_HTML, "w") as f:
        f.write(gerar_html(dados))
    print("\nPronto: " + RELATORIO_HTML)
    if abrir:
        subprocess.run(["open", RELATORIO_HTML])

# ---------------------------------------------------------------- limpeza

def mover_para_lixo(caminho):
    lixo = os.path.join(HOME, ".Trash")
    destino = os.path.join(lixo, os.path.basename(caminho))
    if os.path.exists(destino) or os.path.islink(destino):
        destino += " " + datetime.datetime.now().strftime("%H%M%S")
    shutil.move(caminho, destino)


def cmd_limpar(executar=False, restos=False):
    if not os.path.exists(RELATORIO_JSON):
        print("Rode primeiro: analisar")
        return
    with open(RELATORIO_JSON) as f:
        dados = json.load(f)
    cats = ["cache"] + (["resto"] if restos else [])
    alvos = [i for i in dados["itens"] if i["categoria"] in cats and i["apagavel"] and i["caminho"] and os.path.exists(i["caminho"])]
    alvos.sort(key=lambda x: -x["kb"])
    if not alvos:
        print("Nada para limpar.")
        return
    print("\nItens que podem ser limpos (relatório de %s):\n" % dados["gerado_em"])
    for i in alvos:
        print("  %9s  %s" % (fmt(i["kb"]), i["caminho"]))
    print("\n  Total: %s" % fmt(sum(i["kb"] for i in alvos)))
    if not executar:
        print("\nNada foi apagado. Para limpar de verdade: limpar --executar")
        return
    print("\nVou perguntar um por um. Tudo vai para o Lixo (dá para desfazer até esvaziar o Lixo).")
    print("Feche os apps correspondentes antes (Chrome, Spotify, WhatsApp...).\n")
    movido = 0
    for i in alvos:
        r = input("Mover para o Lixo  %s (%s)? [s/N/q] " % (i["nome"], fmt(i["kb"]))).strip().lower()
        if r == "q":
            break
        if r == "s":
            try:
                mover_para_lixo(i["caminho"])
                movido += i["kb"]
                print("   → movido")
            except Exception as ex:
                print("   ✗ não deu: %s" % ex)
    print("\nMovido para o Lixo: %s. ESVAZIE O LIXO para liberar o espaço de verdade." % fmt(movido))

# ---------------------------------------------------------------- monitor

def notificar(titulo, msg):
    msg = msg.replace('"', "'")
    subprocess.run(["osascript", "-e", 'display notification "%s" with title "%s" sound name "Submarine"' % (msg, titulo)])


def cmd_monitorar():
    total, livre = espaco_disco()
    livre_gb = livre / 1024.0 / 1024.0
    problemas = []
    if livre_gb < LIMITE_LIVRE_GB:
        problemas.append("Disco com %.1f GB livres (ideal %d GB+)." % (livre_gb, LIMITE_LIVRE_GB))
    nivel = sh(["sysctl", "-n", "kern.memorystatus_vm_pressure_level"]).strip()
    if nivel in ("2", "4"):
        problemas.append("Memória quase cheia: feche alguns apps.")
    boot = re.search(r"sec = (\d+)", sh(["sysctl", "-n", "kern.boottime"]))
    if boot:
        dias = (datetime.datetime.now() - datetime.datetime.fromtimestamp(int(boot.group(1)))).days
        if dias >= 7:
            problemas.append("Ligado há %d dias: reinicie." % dias)
    if problemas:
        notificar("Mac Limpeza", " ".join(problemas) + " Abra o Mac Limpeza.")
    print(" ".join(problemas) or "Tudo ok (%.1f GB livres)." % livre_gb)


def cmd_instalar_agendamento():
    os.makedirs(os.path.dirname(AGENT_PLIST), exist_ok=True)
    plist = {
        "Label": AGENT_LABEL,
        "ProgramArguments": ["/usr/bin/python3", os.path.abspath(__file__), "monitorar"],
        "StartCalendarInterval": {"Hour": 10, "Minute": 0},
        "RunAtLoad": True,
        "StandardOutPath": os.path.join(DADOS, "monitor.log"),
        "StandardErrorPath": os.path.join(DADOS, "monitor.log"),
    }
    with open(AGENT_PLIST, "wb") as f:
        plistlib.dump(plist, f)
    subprocess.run(["launchctl", "unload", AGENT_PLIST], capture_output=True)
    subprocess.run(["launchctl", "load", AGENT_PLIST])
    print("Agendado: todo dia às 10h o Mac checa disco, memória e tempo ligado e avisa se precisar.")


def cmd_remover_agendamento():
    subprocess.run(["launchctl", "unload", AGENT_PLIST], capture_output=True)
    if os.path.exists(AGENT_PLIST):
        os.remove(AGENT_PLIST)
    print("Agendamento removido.")


def main():
    a = sys.argv[1:]
    if not a:
        print(__doc__)
    elif a[0] == "analisar":
        cmd_analisar(abrir="--sem-abrir" not in a)
    elif a[0] == "limpar":
        cmd_limpar(executar="--executar" in a, restos="--restos" in a)
    elif a[0] == "monitorar":
        cmd_monitorar()
    elif a[0] == "instalar-agendamento":
        cmd_instalar_agendamento()
    elif a[0] == "remover-agendamento":
        cmd_remover_agendamento()
    else:
        print(__doc__)


if __name__ == "__main__":
    main()
