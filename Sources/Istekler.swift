// İzin kartı, Claude'un soruları ve oturuma prompt yazma alanı.

import AppKit
import SwiftUI

/// Çentikten kendiliğinden açılan kart.
struct UyariIcerik: View {
    @ObservedObject var depo: Depo
    let i: Istek

    var body: some View {
        let digerleri = depo.istekler.count - 1
        VStack(alignment: .leading, spacing: 10) {
            IstekKarti(depo: depo, i: i, proje: true)
            HStack {
                if digerleri > 0 { Text("\(digerleri) istek daha bekliyor").font(.system(size: 12.5)).foregroundColor(Tema.ikinci) }
                Spacer()
                Dugme(metin: "Terminalde cevapla", renk: Tema.ikinci, yukseklik: 32) {
                    if let o = depo.oturumlar.first(where: { $0.oturum == i.oturum }) { terminaliGetir(o.pid) }
                    depo.ertelenen.insert(i.id)
                }
                Dugme(metin: "Sonra", renk: Tema.ikinci, yukseklik: 32) { depo.ertelenen.insert(i.id) }
            }
        }
        .foregroundColor(Tema.yazi)
        .padding(.horizontal, 16)
        .padding(.bottom, 14)
    }
}

struct IstekKarti: View {
    @ObservedObject var depo: Depo
    let i: Istek
    let proje: Bool
    @State private var hazir = false // kart tam farenin altında açılırsa yanlışlıkla basılmasın

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 9) {
                Image(systemName: i.sorular == nil ? "hand.raised.fill" : "questionmark.bubble.fill")
                    .font(.system(size: 15)).foregroundColor(Tema.bekle)
                Text(baslik).font(.system(size: 15.5, weight: .semibold))
                Spacer(minLength: 4)
                if proje { Cip(metin: i.proje, renk: Tema.ikinci) }
            }
            if let sorular = i.sorular, !sorular.isEmpty {
                SoruFormu(sorular: sorular) { depo.cevapla(i, "cevap", cevaplar: $0) }
            } else {
                if let a = i.aciklama, !a.isEmpty {
                    Text(a).font(.system(size: 13.5)).foregroundColor(Tema.ikinci).fixedSize(horizontal: false, vertical: true)
                }
                KodKutusu(metin: i.detay, fark: i.arac == "Edit" || i.arac == "Write")
                izinDugmeleri
            }
        }
        .disabled(!hazir)
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 16).fill(Tema.bekle.opacity(0.09)))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Tema.bekle.opacity(0.35)))
        .onAppear { DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { hazir = true } }
    }

    private var baslik: String {
        let kim = i.ajan.map { "\($0) ajanı" } ?? "Claude"
        if i.sorular != nil { return "\(kim) sana soruyor" }
        switch i.arac {
        case "Bash": return "\(kim) komut çalıştırmak istiyor"
        case "Edit", "Write", "NotebookEdit": return "\(kim) dosya değiştirmek istiyor"
        case "ExitPlanMode": return "\(kim) plana onay istiyor"
        default: return "\(kim) \(i.arac) için izin istiyor"
        }
    }

    @ViewBuilder private var izinDugmeleri: some View {
        if i.kesik {
            Text("İçerik buraya sığmıyor. Tamamını görüp terminalden onayla.")
                .font(.system(size: 13)).foregroundColor(Tema.bekle)
        }
        HStack(spacing: 9) {
            Dugme(metin: "Reddet", ikon: "xmark", renk: Tema.hata, genis: true, yukseklik: 42) { depo.cevapla(i, "ret") }
            if !i.kesik {
                if let kural = i.oturumKurali, !kural.isEmpty {
                    Dugme(metin: "Bu oturumda hep", renk: Tema.yazi, genis: true, yukseklik: 42) { depo.cevapla(i, "oturum") }
                        .help("Bu oturum kapanana kadar sormaz: \(kural)")
                }
                Dugme(metin: "İzin ver", ikon: "checkmark", renk: Tema.tamam, dolu: true, genis: true, yukseklik: 42) { depo.cevapla(i, "izin") }
            }
        }
        if !i.kesik, let kural = i.oturumKurali, !kural.isEmpty {
            Text("“Bu oturumda hep” şunu kapsar: \(kural)")
                .font(.system(size: 12)).foregroundColor(Tema.ikinci).lineLimit(2)
        }
    }
}

/// Onaylanacak içeriğin tamamı; uzunsa kutunun içinde kaydırılır.
struct KodKutusu: View {
    let metin: String
    let fark: Bool

    var body: some View {
        Kaydir(enFazla: 190) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(metin.components(separatedBy: "\n").enumerated()), id: \.offset) { _, satir in
                    Text(satir.isEmpty ? " " : satir).foregroundColor(renk(satir))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .font(.system(size: 12.5, design: .monospaced))
            .textSelection(.enabled)
            .padding(12)
        }
        .background(RoundedRectangle(cornerRadius: 11).fill(Color.black.opacity(0.55)))
        .overlay(RoundedRectangle(cornerRadius: 11).stroke(Tema.cizgi))
    }

    private func renk(_ satir: String) -> Color {
        guard fark else { return Tema.yazi.opacity(0.92) }
        return satir.hasPrefix("+ ") ? Tema.tamam : satir.hasPrefix("- ") ? Tema.hata : Tema.ikinci
    }
}

/// Claude'un çoktan seçmeli soruları. Tek soruda seçeneğe basmak cevabı gönderir.
struct SoruFormu: View {
    let sorular: [Soru]
    let gonder: ([String: String]) -> Void
    @State private var secim: [String: [String]] = [:]

    var body: some View {
        let tekTik = sorular.count == 1 && sorular[0].multiSelect != true
        Kaydir(enFazla: 440) {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(sorular, id: \.self) { s in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(s.question).font(.system(size: 14.5, weight: .medium)).fixedSize(horizontal: false, vertical: true)
                        ForEach(s.options, id: \.self) { o in
                            SecenekDugmesi(o: o, secili: secim[s.question, default: []].contains(o.label), coklu: s.multiSelect == true) {
                                if tekTik { gonder([s.question: o.label]); return }
                                sec(s, o.label)
                            }
                        }
                    }
                }
            }
        }
        if tekTik {
            Text("Başka bir cevap yazmak için terminali kullan.").font(.system(size: 12)).foregroundColor(Tema.ikinci)
        } else {
            Dugme(metin: "Cevabı gönder", ikon: "checkmark", renk: Tema.tamam, dolu: true, genis: true, yukseklik: 42) {
                gonder(secim.mapValues { $0.joined(separator: ", ") })
            }
            .disabled(sorular.contains { secim[$0.question, default: []].isEmpty })
        }
    }

    private func sec(_ s: Soru, _ ad: String) {
        var liste = secim[s.question, default: []]
        if s.multiSelect == true {
            if let k = liste.firstIndex(of: ad) { liste.remove(at: k) } else { liste.append(ad) }
        } else {
            liste = [ad]
        }
        secim[s.question] = liste
    }
}

struct SecenekDugmesi: View {
    let o: SoruSecenek
    let secili: Bool
    let coklu: Bool
    let eylem: () -> Void
    @State private var ustunde = false

    var body: some View {
        Button(action: eylem) {
            HStack(spacing: 11) {
                Image(systemName: secili ? "checkmark.circle.fill" : coklu ? "square" : "circle")
                    .font(.system(size: 16)).foregroundColor(secili ? Tema.tamam : Tema.ikinci)
                VStack(alignment: .leading, spacing: 2) {
                    Text(o.label).font(.system(size: 14, weight: .semibold))
                    if let d = o.description, !d.isEmpty {
                        Text(d).font(.system(size: 12.5)).foregroundColor(Tema.ikinci).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 13)
            .padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 12).fill(secili ? Tema.tamam.opacity(0.14) : ustunde ? Tema.kartUstu : Tema.kart))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { ustunde = $0 }
    }
}

/// Oturuma prompt yazma satırı. Enter gönderir, Option+Enter satır açar.
struct PromptAlani: View {
    @ObservedObject var depo: Depo
    let oturum: String
    let mesgul: Bool
    @FocusState private var odak: Bool

    var body: some View {
        let metin = Binding(get: { depo.taslaklar[oturum] ?? "" }, set: { depo.taslaklar[oturum] = $0 })
        let bos = metin.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if depo.bagliMi(oturum) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .bottom, spacing: 9) {
                    TextField("", text: metin, prompt: Text("Claude'a yaz…").foregroundColor(Tema.ikinci), axis: .vertical)
                        .textFieldStyle(.plain)
                        .font(.system(size: 14))
                        .lineLimit(1...5)
                        .focused($odak)
                        .onSubmit(yolla)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 11)
                        .background(RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.08)))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(odak ? Tema.claude : Tema.cizgi, lineWidth: odak ? 1.5 : 1))
                        .contentShape(Rectangle())
                        .onTapGesture { odak = true }
                    Button(action: yolla) {
                        Image(systemName: "arrow.up").font(.system(size: 16, weight: .bold)).foregroundColor(bos ? Tema.ikinci : .black)
                            .frame(width: 40, height: 40)
                            .background(Circle().fill(bos ? Tema.kartUstu : Tema.claude))
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(bos)
                    .help("Gönder (Enter)")
                }
                if let z = depo.gonderilen[oturum], depo.simdi.timeIntervalSince(z) < 6 {
                    Label(mesgul ? "Sıraya alındı. Claude işini bitirince okuyacak." : "Gönderildi.", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 12.5)).foregroundColor(Tema.tamam)
                }
            }
            .onChange(of: odak) { _, yeni in depo.yaziliyor = yeni }
        } else {
            Text("Buradan yazmak için bu Claude oturumunu kapatıp yeniden aç.")
                .font(.system(size: 12.5)).foregroundColor(Tema.ucuncu)
        }
    }

    private func yolla() {
        depo.gonder(oturum)
        odak = false
    }
}
