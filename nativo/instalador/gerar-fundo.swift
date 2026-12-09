// Desenha o fundo da janela do instalador (.dmg). Rodar: swift gerar-fundo.swift <saida.png> <escala>
import SwiftUI
import AppKit

struct Fundo: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.95, green: 0.98, blue: 0.97), Color(red: 0.88, green: 0.94, blue: 0.98)],
                           startPoint: .top, endPoint: .bottom)
            VStack(spacing: 4) {
                Text("Instalar o Mac Limpeza").font(.system(size: 20, weight: .bold, design: .rounded))
                Text("Arraste o app para a pasta Aplicativos").font(.system(size: 13)).foregroundColor(.secondary)
            }
            .foregroundColor(Color(red: 0.1, green: 0.2, blue: 0.3))
            .position(x: 300, y: 52)
            // seta entre os ícones (app em x=150, Aplicativos em x=450, y=200)
            Image(systemName: "arrow.right")
                .font(.system(size: 44, weight: .heavy))
                .foregroundStyle(LinearGradient(colors: [Color(red: 0.13, green: 0.78, blue: 0.62), Color(red: 0.05, green: 0.45, blue: 0.78)],
                                                startPoint: .leading, endPoint: .trailing))
                .position(x: 300, y: 195)
            Text("Na 1ª vez: botão direito no app → Abrir")
                .font(.system(size: 11)).foregroundColor(.secondary)
                .position(x: 300, y: 340)
        }
        .frame(width: 600, height: 380)
    }
}

let args = CommandLine.arguments
MainActor.assumeIsolated {
    let r = ImageRenderer(content: Fundo())
    r.scale = CGFloat(Double(args[2]) ?? 1)
    guard let img = r.cgImage,
          let png = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:]) else { exit(1) }
    try! png.write(to: URL(fileURLWithPath: args[1]))
}
