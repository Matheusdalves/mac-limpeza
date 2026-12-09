// Gera o ícone do Mac Limpeza (AppIcon.icns). Rodar: swift gerar-icone.swift
import SwiftUI
import AppKit

struct Arco: Shape {
    var de: Double, ate: Double
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.addArc(center: CGPoint(x: r.midX, y: r.midY), radius: r.width / 2,
                 startAngle: .degrees(de), endAngle: .degrees(ate), clockwise: false)
        return p
    }
}

struct Icone: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 230, style: .continuous)
                .fill(LinearGradient(colors: [Color(red: 0.13, green: 0.78, blue: 0.62), Color(red: 0.05, green: 0.45, blue: 0.78)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: 824, height: 824)
                .shadow(color: .black.opacity(0.25), radius: 18, y: 10)
            // medidor
            Arco(de: 150, ate: 390).stroke(Color.white.opacity(0.28), style: StrokeStyle(lineWidth: 64, lineCap: .round))
                .frame(width: 520, height: 520).offset(y: 40)
            Arco(de: 150, ate: 300).stroke(Color.white, style: StrokeStyle(lineWidth: 64, lineCap: .round))
                .frame(width: 520, height: 520).offset(y: 40)
            // ponteiro
            Capsule().fill(Color.white).frame(width: 34, height: 230)
                .offset(y: -115).rotationEffect(.degrees(30)).offset(y: 40)
            Circle().fill(Color.white).frame(width: 96, height: 96).offset(y: 40)
            // brilhos de "limpo"
            Estrela().fill(Color.white).frame(width: 110, height: 110).offset(x: 250, y: -250)
            Estrela().fill(Color.white.opacity(0.85)).frame(width: 60, height: 60).offset(x: 175, y: -320)
        }
        .frame(width: 1024, height: 1024)
    }
}

struct Estrela: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        let c = CGPoint(x: r.midX, y: r.midY), R = r.width / 2, k = R * 0.22
        p.move(to: CGPoint(x: c.x, y: c.y - R))
        p.addQuadCurve(to: CGPoint(x: c.x + R, y: c.y), control: CGPoint(x: c.x + k, y: c.y - k))
        p.addQuadCurve(to: CGPoint(x: c.x, y: c.y + R), control: CGPoint(x: c.x + k, y: c.y + k))
        p.addQuadCurve(to: CGPoint(x: c.x - R, y: c.y), control: CGPoint(x: c.x - k, y: c.y + k))
        p.addQuadCurve(to: CGPoint(x: c.x, y: c.y - R), control: CGPoint(x: c.x - k, y: c.y - k))
        return p
    }
}

MainActor.assumeIsolated {
    let r = ImageRenderer(content: Icone())
    r.scale = 1
    guard let img = r.cgImage,
          let png = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:]) else { exit(1) }
    try! png.write(to: URL(fileURLWithPath: "icone-1024.png"))  // depois: iconutil (ver README)
}
