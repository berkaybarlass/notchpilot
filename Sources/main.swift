// NotchPilot: MacBook'un çentiğinde duran küçük panel.
// Fareyi çentiğe getirince büyür: Claude oturumları, alt ajanlar, izin istekleri
// ve bilgisayarda çalışan localhost sunucuları (işlemci yüküyle) görünür.
// Buradan prompt yazılır, izin soruları cevaplanır (Kopru.swift).
// Claude verisi: ~/.claude/notchpilot/oturumlar/*.json (notchpilot modu yazar).

import AppKit
import Darwin
import SwiftUI

// MARK: - Veri

struct AnaJ: Decodable {
    let durum: String
    let arac: String?
    let izinAraci: String?
    let gorev: String?
    let basladi: Double?
    let degisti: Double?
}

struct AjanJ: Decodable, Identifiable {
    let id: String
    let tur: String
    let aciklama: String
    let durum: String
    let arac: String?
    let izinAraci: String?
    let basladi: Double
    let bitti: Double?
}

struct OturumDurumJ: Decodable {
    let durum: String
    let bekledigi: String?
}

struct OturumJ: Decodable, Identifiable {
    let oturum: String
    let pid: Int32
    let klasor: String
    let ana: AnaJ
    let ajanlar: [AjanJ]
    let oturumDurumu: OturumDurumJ?
    let guncellendi: Double
    var id: String { oturum }

    var proje: String { (klasor as NSString).lastPathComponent }
    var bekliyorMu: Bool {
        oturumDurumu?.durum == "waiting" || ana.durum == "izin" || ajanlar.contains { $0.durum == "izin" }
    }
    var calisiyorMu: Bool { oturumDurumu?.durum == "busy" || ana.durum == "calisiyor" }
    var calisanAjan: Int { ajanlar.filter { $0.durum == "calisiyor" || $0.durum == "izin" }.count }

    var beklemeMetni: String {
        if let izin = ana.izinAraci, ana.durum == "izin" { return "İzin bekliyor: \(izin)" }
        if let ajan = ajanlar.first(where: { $0.durum == "izin" }) {
            return "Ajan izin bekliyor: \(ajan.izinAraci ?? ajan.tur)"
        }
        switch oturumDurumu?.bekledigi {
        case "permission prompt": return "İzin bekliyor"
        case "input needed": return "Cevabını bekliyor"
        case "dialog open": return "Bir pencere açık, seni bekliyor"
        default: return "Seni bekliyor"
        }
    }
}

struct Sunucu: Identifiable, Equatable {
    let port: Int
    let pid: Int32
    let surec: String
    let baslik: String?
    let site: Bool
    var cpu: Double
    var bellekMB: Double
    var id: Int { port }
}

/// Bağlı Android cihazı / emülatör ya da açık iOS simülatörü.
struct Cihaz: Identifiable, Equatable {
    let id: String
    let ad: String
    let ios: Bool
    let durum: String // device, unauthorized, offline, Booted…
    let detay: String
    var hazir: Bool { durum == "device" || durum == "Booted" }
}

// MARK: - Yardımcılar

func sure(_ ms: Double) -> String {
    let sn = max(0, Int((ms / 1000).rounded()))
    if sn < 60 { return "\(sn) sn" }
    let dk = sn / 60
    if dk < 60 { return "\(dk) dk" }
    return "\(dk / 60) sa \(dk % 60) dk"
}

func calistir(_ yol: String, _ arguman: [String]) -> String {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: yol)
    p.arguments = arguman
    let boru = Pipe()
    p.standardOutput = boru
    p.standardError = FileHandle.nullDevice
    do { try p.run() } catch { return "" }
    let veri = boru.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return String(decoding: veri, as: UTF8.self)
}

func yasiyor(_ pid: Int32) -> Bool {
    pid > 0 && (kill(pid, 0) == 0 || errno == EPERM)
}

/// Sürecin başladığı an (saniye). Süreç yaşadıkça değişmez.
func baslangicZamani(_ pid: Int32) -> UInt64 {
    var bilgi = proc_bsdinfo()
    let boy = Int32(MemoryLayout<proc_bsdinfo>.size)
    return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bilgi, boy) == boy ? bilgi.pbi_start_tvsec : 0
}

func ebeveyn(_ pid: Int32) -> Int32 {
    Int32(calistir("/bin/ps", ["-o", "ppid=", "-p", String(pid)]).trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
}

/// Claude'un çalıştığı terminal ya da editör penceresini öne getirir.
func terminaliGetir(_ pid: Int32) {
    var p = pid
    var adim = 0
    while p > 1 && adim < 12 {
        if let app = NSRunningApplication(processIdentifier: p), app.activationPolicy == .regular {
            app.activate()
            return
        }
        p = ebeveyn(p)
        adim += 1
    }
}

// MARK: - Localhost tarayıcı

final class LocalhostTarayici {
    // macOS'un ve editörlerin kendi servisleri: listeye girmez.
    private let gizli = ["ControlCenter", "rapportd", "sharingd", "AirPlayXPCHelper", "remoted", "Code Helper",
                         "NotchPilot", "Spotify", "Dropbox", "figma_agent", "Google Chrome Helper",
                         // mobil test araçlarının arka plan servisleri (cihazlar ayrı bölümde görünür)
                         "adb", "qemu-system", "emulator", "netsimd", "studio", "Android Studio",
                         "OrbStack", "com.docker", "vpnkit", "CoreSimulator", "SimulatorTrampoline", "idb_companion"]
    /// Sürecin adından tanınan servisler: başlık yerine bu ad yazılır.
    private let tanidik: [(on: String, ad: String)] = [("appium", "Appium sunucusu"), ("WebDriverAgent", "WebDriverAgent"),
                                                        ("chromedriver", "ChromeDriver"), ("xcodebuild", "xcodebuild (WDA)")]
    private var yoklananlar: [String: (site: Bool, baslik: String?)?] = [:]
    /// adb sunucusu zaten çalışıyor mu? Çalışmıyorsa cihaz taraması onu başlatmasın.
    private(set) var adbAcik = false

    func tara() -> [Sunucu] {
        var dinleyenler: [(port: Int, pid: Int32, surec: String, v6: Bool)] = []
        var gorulen = Set<Int>()
        var pid: Int32 = 0
        var surec = ""
        adbAcik = false
        for satir in calistir("/usr/sbin/lsof", ["-nP", "-iTCP", "-sTCP:LISTEN", "-Fpcn"]).split(separator: "\n") {
            guard let tur = satir.first else { continue }
            let deger = String(satir.dropFirst())
            switch tur {
            case "p": pid = Int32(deger) ?? 0
            case "c": surec = deger.replacingOccurrences(of: "\\x20", with: " ")
            case "n":
                guard let iki = deger.lastIndex(of: ":"), let port = Int(deger[deger.index(after: iki)...]) else { continue }
                if surec == "adb" { adbAcik = true }
                if gorulen.contains(port) || gizli.contains(where: { surec.hasPrefix($0) }) { continue }
                if surec.range(of: #"^\d+\.\d+\.\d+$"#, options: .regularExpression) != nil { continue } // Claude Code
                gorulen.insert(port)
                dinleyenler.append((port, pid, surec, deger.hasPrefix("[::1]")))
            default: break
            }
        }

        var sonuc: [Sunucu] = []
        for d in dinleyenler {
            let anahtar = "\(d.port):\(d.pid)"
            if yoklananlar[anahtar] == nil { yoklananlar[anahtar] = .some(yokla(port: d.port, v6: d.v6)) }
            guard let yanit = yoklananlar[anahtar] ?? nil else { continue }
            let tanidikAd = tanidik.first { d.surec.localizedCaseInsensitiveContains($0.on) }?.ad
                ?? (d.port == 4723 ? "Appium sunucusu" : nil)
            sonuc.append(Sunucu(port: d.port, pid: d.pid, surec: d.surec, baslik: tanidikAd ?? yanit.baslik, site: yanit.site, cpu: 0, bellekMB: 0))
        }

        // İşlemci ve bellek kullanımı
        if !sonuc.isEmpty {
            let pidler = Set(sonuc.map { String($0.pid) }).joined(separator: ",")
            var olcum: [Int32: (Double, Double)] = [:]
            for satir in calistir("/bin/ps", ["-o", "pid=,%cpu=,rss=", "-p", pidler]).split(separator: "\n") {
                let parca = satir.split(separator: " ", omittingEmptySubsequences: true)
                if parca.count >= 3, let p = Int32(parca[0]), let c = Double(parca[1]), let r = Double(parca[2]) {
                    olcum[p] = (c, r / 1024)
                }
            }
            for i in sonuc.indices {
                if let (c, m) = olcum[sonuc[i].pid] { sonuc[i].cpu = c; sonuc[i].bellekMB = m }
            }
        }
        return sonuc.sorted { ($0.site ? 0 : 1, $0.port) < ($1.site ? 0 : 1, $1.port) } // yüke göre değil: satırlar yer değiştirmesin
    }

    /// HTTP cevabı veriyor mu, HTML mi, başlığı ne? HTTP değilse nil.
    private func yokla(port: Int, v6: Bool) -> (site: Bool, baslik: String?)? {
        let host = v6 ? "[::1]" : "127.0.0.1"
        guard let url = URL(string: "http://\(host):\(port)/") else { return nil }
        var istek = URLRequest(url: url, timeoutInterval: 1.5)
        istek.httpMethod = "GET"
        let bekle = DispatchSemaphore(value: 0)
        var sonuc: (site: Bool, baslik: String?)?
        let gorev = URLSession.shared.dataTask(with: istek) { veri, yanit, _ in
            defer { bekle.signal() }
            guard let http = yanit as? HTTPURLResponse else { return }
            let tip = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
            let metin = String(decoding: (veri ?? Data()).prefix(6000), as: UTF8.self)
            let site = tip.contains("html") || metin.lowercased().contains("<html")
            var baslik: String?
            if let r = metin.range(of: #"(?i)<title[^>]*>([^<]*)</title>"#, options: .regularExpression) {
                baslik = String(metin[r]).replacingOccurrences(of: #"(?i)</?title[^>]*>"#, with: "", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if baslik?.isEmpty == true { baslik = nil }
            }
            sonuc = (site, baslik)
        }
        gorev.resume()
        _ = bekle.wait(timeout: .now() + 2)
        return sonuc
    }
}

// MARK: - Cihaz tarayıcı

enum CihazTarayici {
    /// GUI uygulamasının PATH'i kısadır: adb'yi bilinen yerlerde arar.
    static let adb: String? = {
        let ev = FileManager.default.homeDirectoryForCurrentUser.path
        let env = ProcessInfo.processInfo.environment
        let adaylar = [env["ANDROID_HOME"], env["ANDROID_SDK_ROOT"]].compactMap { $0 }.map { "\($0)/platform-tools/adb" }
            + ["\(ev)/Library/Android/sdk/platform-tools/adb", "/opt/homebrew/bin/adb", "/usr/local/bin/adb"]
        return adaylar.first { FileManager.default.isExecutableFile(atPath: $0) }
    }()

    static func android(adbAcik: Bool) -> [Cihaz] {
        guard adbAcik, let adbYolu = CihazTarayici.adb else { return [] }
        var liste: [Cihaz] = []
        for satir in calistir(adbYolu, ["devices", "-l"]).split(separator: "\n").dropFirst() {
            let parca = satir.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            guard parca.count >= 2 else { continue }
            var bilgi: [String: String] = [:]
            for p in parca.dropFirst(2) {
                let kv = p.split(separator: ":", maxSplits: 1)
                if kv.count == 2 { bilgi[String(kv[0])] = String(kv[1]) }
            }
            let model = (bilgi["model"] ?? parca[0]).replacingOccurrences(of: "_", with: " ")
            let tur = parca[0].hasPrefix("emulator-") ? "Emülatör" : bilgi["usb"] != nil ? "USB" : parca[0].contains(":") ? "Wi-Fi" : "Android"
            liste.append(Cihaz(id: "a:" + parca[0], ad: model, ios: false, durum: parca[1], detay: "\(tur) · \(parca[0])"))
        }
        return liste
    }

    /// simctl doğrudan Xcode'dan çağrılır: /usr/bin/xcrun kalıbı Xcode yoksa kurulum penceresi açabilir.
    static let simctl: String? = {
        let gelistirici = calistir("/usr/bin/xcode-select", ["-p"]).trimmingCharacters(in: .whitespacesAndNewlines)
        let yol = "\(gelistirici)/usr/bin/simctl"
        return !gelistirici.isEmpty && FileManager.default.isExecutableFile(atPath: yol) ? yol : nil
    }()

    static func iosSimulatorler() -> [Cihaz] {
        guard let simctlYolu = CihazTarayici.simctl else { return [] }
        let cikti = calistir(simctlYolu, ["list", "devices", "booted", "-j"])
        guard let kok = try? JSONSerialization.jsonObject(with: Data(cikti.utf8)) as? [String: Any],
              let gruplar = kok["devices"] as? [String: [[String: Any]]] else { return [] }
        var liste: [Cihaz] = []
        for (calisma, cihazlar) in gruplar {
            // com.apple.CoreSimulator.SimRuntime.iOS-17-2 → iOS 17.2
            let surum = calisma.split(separator: ".").last.map { s -> String in
                let p = s.split(separator: "-")
                return p.count > 1 ? "\(p[0]) " + p.dropFirst().joined(separator: ".") : String(s)
            } ?? ""
            for c in cihazlar {
                guard let ad = c["name"] as? String, let udid = c["udid"] as? String else { continue }
                liste.append(Cihaz(id: "i:" + udid, ad: ad, ios: true, durum: c["state"] as? String ?? "", detay: "Simülatör · \(surum)"))
            }
        }
        return liste.sorted { $0.ad < $1.ad }
    }
}

/// Bildirim sesleri. Sessiz ayarı hatırlanır.
enum Ses {
    static var acik: Bool {
        get { !UserDefaults.standard.bool(forKey: "sessiz") }
        set { UserDefaults.standard.set(!newValue, forKey: "sessiz") }
    }
    static func izin() { cal("Funk") }
    static func bitti() { cal("Glass") }
    private static func cal(_ ad: String) {
        guard acik else { return }
        NSSound(named: NSSound.Name(ad))?.play()
    }
}

// MARK: - Durum deposu

final class Depo: ObservableObject {
    @Published var oturumlar: [OturumJ] = []
    @Published var sunucular: [Sunucu] = []
    @Published var cihazlar: [Cihaz] = []
    @Published var sesAcik = Ses.acik { didSet { Ses.acik = sesAcik } }
    private var oncekiDurum: [String: String] = [:] // oturum → son ana durum; "bitti"ye geçişte ses
    @Published var simdi = Date()
    @Published var acik = false
    @Published var sonGorulme = Date().timeIntervalSince1970 * 1000
    @Published var istekler: [Istek] = []
    @Published var ertelenen = Set<String>()
    @Published var taslaklar: [String: String] = [:]
    @Published var gonderilen: [String: Date] = [:]
    @Published var yaziliyor = false // bir yazı alanı odakta: panel kendiliğinden kapanmaz
    private var sonBaglanti: [String: Date] = [:]
    private let kopru = Kopru()
    var icerikYukseklik: CGFloat = 0

    private let klasor = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".claude/notchpilot/oturumlar")
    private let tarayici = LocalhostTarayici()
    private let kuyruk = DispatchQueue(label: "notchpilot.tarama", qos: .utility)
    private var zamanlayicilar: [Timer] = []

    func basla() {
        kopru.istekGeldi = { [weak self] i in
            self?.istekler.append(i)
            Ses.izin()
        }
        kopru.istekKapandi = { [weak self] id in self?.istegiKaldir(id) }
        kopru.oturumBagli = { [weak self] o in self?.sonBaglanti[o] = Date() }
        if !ProcessInfo.processInfo.environment.keys.contains(where: { $0.hasPrefix("NOTCHPILOT_") }) { kopru.basla() } // testte canlı uygulamanın soketine dokunma
        oturumlariOku()
        localhostTara()
        zamanlayicilar.append(Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.oturumlariOku()
            self?.simdi = Date()
        })
        zamanlayicilar.append(Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            self?.localhostTara()
        })
    }

    func oturumlariOku() {
        let dosyalar = (try? FileManager.default.contentsOfDirectory(at: klasor, includingPropertiesForKeys: nil)) ?? []
        var liste: [OturumJ] = []
        for dosya in dosyalar where dosya.pathExtension == "json" {
            guard let veri = try? Data(contentsOf: dosya),
                  let o = try? JSONDecoder().decode(OturumJ.self, from: veri) else { continue }
            if !yasiyor(o.pid) {
                try? FileManager.default.removeItem(at: dosya) // kapanmış oturum
                continue
            }
            liste.append(o)
        }
        // Bir oturum yeni bittiyse (önceden görülüp de başka durumdaysa) ses çal.
        var yeniDurum: [String: String] = [:]
        for o in liste {
            yeniDurum[o.oturum] = o.ana.durum
            if o.ana.durum == "bitti", let eski = oncekiDurum[o.oturum], eski != "bitti" { Ses.bitti() }
        }
        oncekiDurum = yeniDurum
        // Sıra yalnız açılış zamanına bağlı: durum değişince kartlar yer değiştirmez (tıklarken ve yazarken kaymasın).
        let acilis = Dictionary(liste.map { ($0.oturum, baslangicZamani($0.pid)) }, uniquingKeysWith: { a, _ in a })
        liste.sort { (acilis[$0.oturum] ?? 0, $0.oturum) < (acilis[$1.oturum] ?? 0, $1.oturum) }
        oturumlar = liste
    }

    func localhostTara() {
        kuyruk.async { [weak self] in
            guard let self else { return }
            let liste = self.tarayici.tara()
            let cihazlar = CihazTarayici.android(adbAcik: self.tarayici.adbAcik) + CihazTarayici.iosSimulatorler()
            DispatchQueue.main.async {
                self.sunucular = liste
                if self.cihazlar != cihazlar { self.cihazlar = cihazlar }
            }
        }
    }

    func durdur(_ s: Sunucu) {
        kill(s.pid, SIGTERM)
        kuyruk.asyncAfter(deadline: .now() + 1) { [weak self] in self?.localhostTara() }
    }

    // Prompt ve izin cevabı
    /// Fare gelmeden kendiliğinden açılan izin kartı.
    var uyari: Istek? { acik ? nil : istekler.first { !ertelenen.contains($0.id) } }

    func bagliMi(_ oturum: String) -> Bool { (sonBaglanti[oturum].map { simdi.timeIntervalSince($0) < 45 }) ?? false }

    func testBaglantisi(_ oturum: String) { sonBaglanti[oturum] = Date() }

    func gonder(_ oturum: String) {
        let metin = (taslaklar[oturum] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !metin.isEmpty else { return }
        kopru.promptGonder(oturum, metin)
        taslaklar[oturum] = ""
        gonderilen[oturum] = Date()
    }

    func cevapla(_ i: Istek, _ karar: String, not: String? = nil, cevaplar: [String: String]? = nil) {
        var govde: [String: Any] = ["karar": karar]
        if let not { govde["not"] = not }
        if let cevaplar { govde["cevaplar"] = cevaplar }
        kopru.cevapla(i.id, govde)
        istegiKaldir(i.id)
    }

    private func istegiKaldir(_ id: String) {
        istekler.removeAll { $0.id == id }
        ertelenen.remove(id)
    }

    // Kapalıyken çentikte görünen özet
    var bekleyen: OturumJ? { oturumlar.first { $0.bekliyorMu } }
    var calisanSayisi: Int { oturumlar.filter { $0.calisiyorMu }.count }
    var ajanSayisi: Int { oturumlar.reduce(0) { $0 + $1.calisanAjan } }
    /// Çalışan Claude oturumları ve alt ajanları birlikte.
    var aktifAjan: Int { calisanSayisi + ajanSayisi }
    var yeniBiten: OturumJ? {
        oturumlar.first { $0.ana.durum == "bitti" && ($0.ana.degisti ?? 0) > sonGorulme }
    }
    var yorucuSunucu: Bool { sunucular.contains { $0.cpu >= Tema.yuk } }
    var toplamCPU: Double { sunucular.reduce(0) { $0 + $1.cpu } }
    var calisanlar: [OturumJ] { oturumlar.filter { $0.calisiyorMu && !$0.bekliyorMu } }
    var bekleyenSayisi: Int { oturumlar.filter { $0.bekliyorMu }.count }
    var simdiMs: Double { simdi.timeIntervalSince1970 * 1000 }
    /// Kapalıyken kanatlarda gösterecek bir şey var mı?
    var kapaliAktif: Bool { bekleyen != nil || calisanSayisi > 0 || yeniBiten != nil || !sunucular.isEmpty }
}

// MARK: - Tasarım

enum Tema {
    static let claude = Color(red: 0.85, green: 0.47, blue: 0.34)
    static let bekle = Color(red: 1.00, green: 0.76, blue: 0.29)
    static let tamam = Color(red: 0.24, green: 0.86, blue: 0.52)
    static let hata = Color(red: 1.00, green: 0.37, blue: 0.34)
    static let yazi = Color.white
    static let ikinci = Color.white.opacity(0.62)
    static let ucuncu = Color.white.opacity(0.38)
    static let kart = Color.white.opacity(0.06)
    static let kartUstu = Color.white.opacity(0.10)
    static let cizgi = Color.white.opacity(0.08)
    static let yuk: Double = 20 // bu yüzdenin üstündeki sunucu "şarj yiyor" sayılır
}

func aracIkonu(_ arac: String) -> String {
    let ad = arac.split(separator: " ").first.map(String.init) ?? arac
    switch ad {
    case "Bash": return "terminal"
    case "Read": return "doc.text"
    case "Edit", "Write", "NotebookEdit": return "pencil"
    case "Grep", "Glob": return "magnifyingglass"
    case "WebFetch", "WebSearch": return "globe"
    case "Agent", "Task": return "person.2"
    case "Skill": return "wand.and.stars"
    default: return "hammer"
    }
}

/// Üstü düz, altı yuvarlak: çentiğin devamı gibi duran şekil.
struct CentikSekli: Shape {
    var yaricap: CGFloat
    var animatableData: CGFloat {
        get { yaricap }
        set { yaricap = newValue }
    }

    func path(in r: CGRect) -> Path {
        let y = min(yaricap, r.height / 2, r.width / 2)
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - y))
        p.addQuadCurve(to: CGPoint(x: r.maxX - y, y: r.maxY), control: CGPoint(x: r.maxX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX + y, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.minX, y: r.maxY - y), control: CGPoint(x: r.minX, y: r.maxY))
        p.closeSubpath()
        return p
    }
}

/// Yanıp sönen durum noktası.
struct Nabiz: View {
    let renk: Color
    var boy: CGFloat = 7
    @State private var acik = false

    var body: some View {
        ZStack {
            Circle().fill(renk.opacity(0.35)).frame(width: boy * 2.2, height: boy * 2.2)
                .scaleEffect(acik ? 1 : 0.4).opacity(acik ? 0 : 0.9)
            Circle().fill(renk).frame(width: boy, height: boy)
        }
        .frame(width: boy * 2.2, height: boy * 2.2)
        .onAppear {
            withAnimation(.easeOut(duration: 1.2).repeatForever(autoreverses: false)) { acik = true }
        }
    }
}

/// Çalışan ajan sayısı kadar küçük, sırayla parlayan çubuk.
struct AjanCubuklari: View {
    let sayi: Int
    @State private var faz = false

    var body: some View {
        HStack(spacing: 2.5) {
            ForEach(0..<min(sayi, 5), id: \.self) { i in
                Capsule().fill(Tema.claude)
                    .frame(width: 3, height: faz ? 11 : 5)
                    .animation(.easeInOut(duration: 0.5).repeatForever().delay(Double(i) * 0.12), value: faz)
            }
        }
        .frame(height: 12)
        .onAppear { faz = true }
    }
}

/// Çalışan ajanın yanında dönen küçük yay.
struct Donen: View {
    let renk: Color
    @State private var aci = 0.0

    var body: some View {
        Circle().trim(from: 0, to: 0.7)
            .stroke(renk, style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
            .frame(width: 10, height: 10)
            .rotationEffect(.degrees(aci))
            .onAppear { withAnimation(.linear(duration: 0.9).repeatForever(autoreverses: false)) { aci = 360 } }
    }
}

struct Cip: View {
    let metin: String
    let renk: Color

    var body: some View {
        Text(metin)
            .font(.system(size: 12, weight: .semibold))
            .foregroundColor(renk)
            .padding(.horizontal, 9)
            .padding(.vertical, 3.5)
            .background(Capsule().fill(renk.opacity(0.16)))
    }
}

struct IkonDugme: View {
    let ikon: String
    let ipucu: String
    var renk: Color = Tema.ikinci
    let eylem: () -> Void
    @State private var ustunde = false

    var body: some View {
        Button(action: eylem) {
            Image(systemName: ikon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(ustunde ? .white : renk)
                .frame(width: 34, height: 32)
                .background(RoundedRectangle(cornerRadius: 9).fill(ustunde ? Tema.kartUstu : Tema.kart))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(ipucu)
        .onHover { ustunde = $0 }
    }
}

/// Yazılı büyük düğme. `dolu` ana eylem içindir.
struct Dugme: View {
    let metin: String
    var ikon: String? = nil
    var renk: Color = .white
    var dolu = false
    var genis = false
    var yukseklik: CGFloat = 38
    let eylem: () -> Void
    @State private var ustunde = false
    @Environment(\.isEnabled) private var etkin

    var body: some View {
        Button(action: eylem) {
            HStack(spacing: 7) {
                if let ikon { Image(systemName: ikon).font(.system(size: 13, weight: .bold)) }
                Text(metin).font(.system(size: 13.5, weight: .semibold)).lineLimit(1)
            }
            .foregroundColor(dolu ? .black : renk)
            .padding(.horizontal, 14)
            .frame(maxWidth: genis ? .infinity : nil)
            .frame(height: yukseklik)
            .background(RoundedRectangle(cornerRadius: 11).fill(dolu ? renk.opacity(ustunde ? 1 : 0.9) : renk.opacity(ustunde ? 0.24 : 0.13)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(etkin ? 1 : 0.45)
        .onHover { ustunde = $0 }
    }
}

// MARK: Kapalı hâl (çentiğin iki kanadı)

struct Kanatlar: View {
    @ObservedObject var depo: Depo
    let centikGenislik: CGFloat
    let kanat: CGFloat

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 6) { sol }
                .frame(width: kanat, alignment: .leading)
            Spacer(minLength: centikGenislik)
            HStack(spacing: 6) { sag }
                .frame(width: kanat, alignment: .trailing)
        }
        .padding(.horizontal, 14)
        .font(.system(size: 11.5, weight: .semibold, design: .rounded))
    }

    @ViewBuilder private var sol: some View {
        if depo.bekleyen != nil {
            Nabiz(renk: Tema.bekle, boy: 7)
            Text("İzin").foregroundColor(Tema.bekle)
        } else if depo.calisanSayisi > 0 {
            Image(systemName: "sparkle").foregroundColor(Tema.claude)
                .symbolEffect(.pulse, options: .repeating)
            if depo.ajanSayisi > 0 { AjanCubuklari(sayi: depo.ajanSayisi) }
        } else if depo.yeniBiten != nil {
            Image(systemName: "checkmark.circle.fill").foregroundColor(Tema.tamam)
            Text("Bitti").foregroundColor(Tema.tamam)
        }
    }

    @ViewBuilder private var sag: some View {
        if let o = depo.bekleyen {
            Text(o.proje).foregroundColor(Tema.bekle).lineLimit(1)
        } else if let o = depo.calisanlar.first, let basladi = o.ana.basladi {
            Text(verbatim: saat(depo.simdiMs - basladi)).monospacedDigit().foregroundColor(Tema.ikinci)
        } else if !depo.sunucular.isEmpty {
            Text(verbatim: "\(depo.sunucular.count)")
                .foregroundColor(depo.yorucuSunucu ? Tema.bekle : Tema.ikinci)
            Image(systemName: depo.yorucuSunucu ? "bolt.fill" : "network")
                .foregroundColor(depo.yorucuSunucu ? Tema.bekle : Tema.ikinci)
        }
    }

    private func saat(_ ms: Double) -> String {
        let sn = max(0, Int(ms / 1000))
        return sn >= 3600 ? String(format: "%d:%02d:%02d", sn / 3600, sn / 60 % 60, sn % 60)
            : String(format: "%d:%02d", sn / 60, sn % 60)
    }
}

/// Kapalı çentik: kameranın iki yanında sabit genişlikte siyah kanat. Boyut hiçbir durumda değişmez.
/// Sol: izin / çalışan ajan sayısı / bitti. Sağ: açık localhost sayısı.
struct KapaliCentik: View {
    @ObservedObject var depo: Depo
    let centikGenislik: CGFloat
    static let kanat: CGFloat = 46

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 3) { sol }
                .frame(width: KapaliCentik.kanat - 8, alignment: .leading)
            Spacer(minLength: centikGenislik)
            HStack(spacing: 3) { sag }
                .foregroundColor(sagRenk)
                .frame(width: KapaliCentik.kanat - 8, alignment: .trailing)
        }
        .padding(.horizontal, 8)
        .font(.system(size: 11.5, weight: .semibold, design: .rounded))
        .lineLimit(1)
        .animation(.easeInOut(duration: 0.2), value: depo.aktifAjan)
        .animation(.easeInOut(duration: 0.2), value: depo.sunucular.count)
    }

    @ViewBuilder private var sol: some View {
        if depo.bekleyen != nil {
            Nabiz(renk: Tema.bekle, boy: 5)
            Text("İzin").font(.system(size: 11, weight: .semibold, design: .rounded)).foregroundColor(Tema.bekle)
        } else if depo.aktifAjan > 0 {
            Image(systemName: "sparkle").foregroundColor(Tema.claude).symbolEffect(.pulse, options: .repeating)
            Text(verbatim: "\(depo.aktifAjan)").monospacedDigit().foregroundColor(Tema.claude)
        } else if depo.yeniBiten != nil {
            Image(systemName: "checkmark").foregroundColor(Tema.tamam)
        }
    }

    @ViewBuilder private var sag: some View {
        if !depo.sunucular.isEmpty {
            Text(verbatim: "\(depo.sunucular.count)").monospacedDigit()
            Image(systemName: depo.yorucuSunucu ? "bolt.fill" : "network")
        }
    }
    private var sagRenk: Color { depo.yorucuSunucu ? Tema.bekle : Tema.tamam }
}

// MARK: Açık hâl

struct OturumKarti: View {
    @ObservedObject var depo: Depo
    let o: OturumJ
    let simdi: Double

    var body: some View {
        let istekler = depo.istekler.filter { $0.oturum == o.oturum }
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Circle().fill(renk).frame(width: 9, height: 9)
                Text(o.proje).font(.system(size: 15.5, weight: .semibold)).lineLimit(1)
                Cip(metin: durumMetni, renk: renk)
                Spacer(minLength: 4)
                if o.calisiyorMu, let b = o.ana.basladi {
                    Text(sure(simdi - b)).font(.system(size: 12.5)).monospacedDigit().foregroundColor(Tema.ikinci)
                }
                Dugme(metin: "Terminal", ikon: "arrow.up.forward.app", renk: Tema.ikinci, yukseklik: 32) { terminaliGetir(o.pid) }
            }
            if let gorev = o.ana.gorev {
                Text(gorev).font(.system(size: 13.5)).foregroundColor(Tema.ikinci).lineLimit(2)
            }
            if !istekler.isEmpty {
                ForEach(istekler) { IstekKarti(depo: depo, i: $0, proje: false) }
            } else if o.bekliyorMu {
                HStack(spacing: 8) {
                    Image(systemName: "hand.raised.fill")
                    Text("\(o.beklemeMetni). Terminalden cevapla.").lineLimit(2)
                }
                .font(.system(size: 13, weight: .medium)).foregroundColor(Tema.bekle)
            } else if o.calisiyorMu, let arac = o.ana.arac {
                Label { Text(arac).lineLimit(1) } icon: { Image(systemName: aracIkonu(arac)) }
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundColor(Tema.ucuncu)
            }
            let ajanlar = o.ajanlar.filter(gosterilsin)
            if !ajanlar.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(ajanlar) { AjanSatiri(a: $0, simdi: simdi) }
                }
            }
            PromptAlani(depo: depo, oturum: o.oturum, mesgul: o.calisiyorMu || o.bekliyorMu)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 16).fill(Tema.kart))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(o.bekliyorMu || !istekler.isEmpty ? Tema.bekle.opacity(0.45) : Tema.cizgi))
    }

    private func gosterilsin(_ a: AjanJ) -> Bool {
        a.durum == "calisiyor" || a.durum == "izin" || (simdi - (a.bitti ?? simdi)) < 120_000
    }

    private var durumMetni: String {
        if o.bekliyorMu { return "seni bekliyor" }
        if o.calisiyorMu { return "çalışıyor" }
        switch o.ana.durum {
        case "bitti": return "bitti · sıra sende"
        case "durdu": return "durduruldu"
        default: return "boşta"
        }
    }

    private var renk: Color {
        o.bekliyorMu ? Tema.bekle : o.calisiyorMu ? Tema.claude : o.ana.durum == "bitti" ? Tema.tamam : Tema.ucuncu
    }
}

struct AjanSatiri: View {
    let a: AjanJ
    let simdi: Double

    var body: some View {
        HStack(spacing: 7) {
            ikon.frame(width: 14)
            Text(a.tur).font(.system(size: 11.5, weight: .semibold)).foregroundColor(Tema.ikinci)
                .padding(.horizontal, 5).padding(.vertical, 1.5)
                .background(RoundedRectangle(cornerRadius: 4).fill(Color.white.opacity(0.08)))
            Text(a.durum == "izin" ? "izin bekliyor: \(a.izinAraci ?? "")" : a.aciklama)
                .font(.system(size: 13))
                .foregroundColor(a.durum == "izin" ? Tema.bekle : a.bitti == nil ? Tema.yazi : Tema.ucuncu)
                .lineLimit(1)
            Spacer(minLength: 4)
            Text(a.bitti == nil ? sure(simdi - a.basladi) : "bitti")
                .font(.system(size: 12)).monospacedDigit().foregroundColor(Tema.ucuncu)
        }
    }

    @ViewBuilder private var ikon: some View {
        switch a.durum {
        case "calisiyor": Donen(renk: Tema.claude)
        case "izin": Image(systemName: "hand.raised.fill").font(.system(size: 10)).foregroundColor(Tema.bekle)
        case "bitti": Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundColor(Tema.tamam)
        case "hata": Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundColor(Tema.hata)
        default: Image(systemName: "stop.fill").font(.system(size: 8)).foregroundColor(Tema.ucuncu)
        }
    }
}

struct SunucuSatiri: View {
    let s: Sunucu
    let durdur: () -> Void
    @State private var emin = false
    @State private var ustunde = false

    var body: some View {
        let agir = s.cpu >= Tema.yuk
        HStack(spacing: 10) {
            Image(systemName: s.site ? "globe" : "server.rack")
                .font(.system(size: 15)).foregroundColor(agir ? Tema.bekle : Tema.tamam).frame(width: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: "localhost:\(s.port)").font(.system(size: 13.5, weight: .semibold, design: .monospaced))
                Text(s.baslik ?? "\(s.site ? "Web sitesi" : "Servis") · \(s.surec)")
                    .font(.system(size: 12)).foregroundColor(Tema.ikinci).lineLimit(1)
            }
            .help(s.surec)
            Spacer(minLength: 6)
            yukGostergesi(agir: agir)
            Text(String(format: "%.0f MB", s.bellekMB)).font(.system(size: 12)).monospacedDigit()
                .foregroundColor(Tema.ucuncu).frame(width: 58, alignment: .trailing)
            Dugme(metin: "Aç", ikon: "safari", renk: Tema.yazi, yukseklik: 32) {
                NSWorkspace.shared.open(URL(string: "http://localhost:\(s.port)")!)
            }
            Dugme(metin: emin ? "Emin misin?" : "Durdur", renk: emin ? Tema.hata : agir ? Tema.bekle : Tema.ikinci, dolu: emin, yukseklik: 32) {
                if emin { durdur(); return }
                emin = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { emin = false }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 14).fill(ustunde ? Tema.kartUstu : Tema.kart))
        .onHover { ustunde = $0 }
    }

    private func yukGostergesi(agir: Bool) -> some View {
        HStack(spacing: 5) {
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.10))
                Capsule().fill(agir ? Tema.bekle : Tema.tamam)
                    .frame(width: max(2, 36 * min(s.cpu, 100) / 100))
            }
            .frame(width: 36, height: 4)
            Text(String(format: "%%%.0f", s.cpu)).font(.system(size: 12, weight: .semibold)).monospacedDigit()
                .foregroundColor(agir ? Tema.bekle : Tema.ikinci).frame(width: 34, alignment: .trailing)
        }
        .help("İşlemci kullanımı")
    }
}

struct CihazSatiri: View {
    let c: Cihaz

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: c.ios ? "iphone" : "candybarphone")
                .font(.system(size: 15)).foregroundColor(c.hazir ? Tema.tamam : Tema.bekle).frame(width: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(c.ad).font(.system(size: 13.5, weight: .semibold)).lineLimit(1)
                Text(c.detay).font(.system(size: 12)).foregroundColor(Tema.ikinci).lineLimit(1)
            }
            Spacer(minLength: 6)
            if !c.hazir {
                Cip(metin: c.durum == "unauthorized" ? "izin bekliyor" : c.durum, renk: Tema.bekle)
                    .help(c.durum == "unauthorized" ? "Cihazda USB hata ayıklama iznini onayla" : c.durum)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 14).fill(Tema.kart))
    }
}

struct BolumBasligi: View {
    let baslik: String
    let ikon: String
    var sag: AnyView? = nil

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: ikon).font(.system(size: 13, weight: .bold))
            Text(baslik).font(.system(size: 14, weight: .semibold))
            Spacer()
            if let sag { sag }
        }
        .foregroundColor(Tema.ikinci)
    }
}

struct BosDurum: View {
    let ikon: String
    let metin: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: ikon).foregroundColor(Tema.ucuncu)
            Text(metin).font(.system(size: 13.5)).foregroundColor(Tema.ikinci)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(Tema.kart))
    }
}

struct AcikIcerik: View {
    @ObservedObject var depo: Depo

    var body: some View {
        let simdi = depo.simdiMs
        VStack(alignment: .leading, spacing: 10) {
            BolumBasligi(baslik: "Claude", ikon: "sparkle", sag: AnyView(ozetCipleri))
            if depo.oturumlar.isEmpty {
                BosDurum(ikon: "moon.zzz", metin: "Açık Claude oturumu yok.")
            }
            ForEach(depo.oturumlar) { OturumKarti(depo: depo, o: $0, simdi: simdi) }

            if !depo.cihazlar.isEmpty {
                BolumBasligi(baslik: "Cihazlar", ikon: "iphone.gen3").padding(.top, 6)
                ForEach(depo.cihazlar) { CihazSatiri(c: $0) }
            }

            BolumBasligi(baslik: "Localhost", ikon: "network", sag: AnyView(cpuOzeti)).padding(.top, 6)
            if depo.sunucular.isEmpty {
                BosDurum(ikon: "leaf", metin: "Çalışan localhost yok, şarjın güvende.")
            }
            ForEach(depo.sunucular.prefix(6)) { s in SunucuSatiri(s: s) { depo.durdur(s) } }
            if depo.sunucular.count > 6 {
                Text("+\(depo.sunucular.count - 6) sunucu daha").font(.system(size: 12.5)).foregroundColor(Tema.ucuncu)
            }

            HStack {
                Text("NotchPilot").font(.system(size: 12, weight: .medium)).foregroundColor(Tema.ucuncu)
                Spacer()
                IkonDugme(ikon: depo.sesAcik ? "speaker.wave.2.fill" : "speaker.slash.fill",
                          ipucu: depo.sesAcik ? "Sesleri kapat" : "Sesleri aç", renk: Tema.ucuncu) { depo.sesAcik.toggle() }
                IkonDugme(ikon: "power", ipucu: "NotchPilot'u kapat", renk: Tema.ucuncu) { NSApp.terminate(nil) }
            }
            .padding(.top, 2)
        }
        .foregroundColor(Tema.yazi)
        .padding(.horizontal, 16)
        .padding(.bottom, 12)
    }

    private var ozetCipleri: some View {
        HStack(spacing: 5) {
            if depo.bekleyenSayisi > 0 { Cip(metin: "\(depo.bekleyenSayisi) bekliyor", renk: Tema.bekle) }
            if depo.calisanSayisi > 0 { Cip(metin: "\(depo.calisanSayisi) çalışıyor", renk: Tema.claude) }
            if depo.ajanSayisi > 0 { Cip(metin: "\(depo.ajanSayisi) ajan", renk: Tema.claude) }
        }
    }

    private var cpuOzeti: some View {
        HStack(spacing: 5) {
            if depo.yorucuSunucu { Cip(metin: "şarj yiyen var", renk: Tema.bekle) }
            if !depo.sunucular.isEmpty {
                Text(String(format: "toplam %%%.0f işlemci", depo.toplamCPU)).font(.system(size: 12.5)).monospacedDigit()
            }
        }
    }
}

// MARK: Kök

/// İçerik ekrana sığmazsa kaydırılır.
struct Kaydir<Icerik: View>: View {
    let enFazla: CGFloat
    @ViewBuilder let icerik: Icerik
    @State private var boy: CGFloat = 300

    var body: some View {
        ScrollView(.vertical, showsIndicators: boy > enFazla) {
            icerik.background(GeometryReader { g in
                Color.clear
                    .onAppear { boy = g.size.height }
                    .onChange(of: g.size.height) { _, yeni in boy = yeni }
            })
        }
        .scrollDisabled(boy <= enFazla)
        .frame(height: min(boy, enFazla))
    }
}

struct KokGorunum: View {
    @ObservedObject var depo: Depo
    let centik: CGSize
    let acikGenislik: CGFloat
    let uyariGenislik: CGFloat
    let enFazlaYukseklik: CGFloat

    var body: some View {
        let kanat: CGFloat = depo.bekleyen != nil ? 92 : 64
        // Kapalıyken sabit genişlik: kameranın iki yanında simgelerin durduğu kanatlar, hiç değişmez.
        let kapaliGenislik = centik.width + 2 * KapaliCentik.kanat
        let uyari = depo.uyari
        let buyuk = depo.acik || uyari != nil
        let genislik = depo.acik ? acikGenislik : uyari != nil ? uyariGenislik : kapaliGenislik

        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                CentikSekli(yaricap: buyuk ? 26 : centik.height / 2.6)
                    .fill(Color.black)
                    .overlay(CentikSekli(yaricap: buyuk ? 26 : centik.height / 2.6)
                        .stroke(Color.white.opacity(buyuk ? 0.07 : 0), lineWidth: 1))
                VStack(spacing: 0) {
                    if buyuk {
                        Kanatlar(depo: depo, centikGenislik: centik.width, kanat: kanat)
                            .frame(height: centik.height)
                            .transition(.opacity)
                    } else {
                        KapaliCentik(depo: depo, centikGenislik: centik.width)
                            .frame(height: centik.height)
                            .transition(.opacity)
                    }
                    if depo.acik {
                        Kaydir(enFazla: enFazlaYukseklik - centik.height - 24) { AcikIcerik(depo: depo) }
                            .padding(.top, 12)
                            .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .top)))
                    } else if let uyari {
                        UyariIcerik(depo: depo, i: uyari)
                            .id(uyari.id)
                            .padding(.top, 10)
                            .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .top)))
                    }
                }
            }
            .frame(width: genislik)
            .fixedSize(horizontal: false, vertical: true)
            .background(GeometryReader { g in
                Color.clear
                    .onAppear { depo.icerikYukseklik = g.size.height }
                    .onChange(of: g.size.height) { _, yeni in depo.icerikYukseklik = yeni }
            })
            .shadow(color: parilti, radius: buyuk ? 18 : 10, y: buyuk ? 8 : 2)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(.spring(response: 0.26, dampingFraction: 0.8), value: depo.acik)
        .animation(.spring(response: 0.32, dampingFraction: 0.8), value: uyari?.id)
    }

    /// Kapalıyken izin bekleyen varsa çentiğin altında sarı ışık.
    private var parilti: Color {
        if depo.acik || depo.uyari != nil { return .black.opacity(0.5) }
        return depo.bekleyen != nil ? Tema.bekle.opacity(0.55) : .clear
    }
}

// MARK: - Pencere

final class CentikPaneli: NSPanel {
    override var canBecomeKey: Bool { true }

    /// Uygulamanın menüsü olmadığı için kopyala/yapıştır kısayolları burada karşılanır.
    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        let tuslar = e.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let eylemler: [String: Selector] = ["c": #selector(NSText.copy(_:)), "v": #selector(NSText.paste(_:)),
                                            "x": #selector(NSText.cut(_:)), "a": #selector(NSText.selectAll(_:)),
                                            "z": Selector(("undo:"))]
        if tuslar == .command, let eylem = eylemler[e.charactersIgnoringModifiers ?? ""], NSApp.sendAction(eylem, to: nil, from: self) { return true }
        return super.performKeyEquivalent(with: e)
    }
}

final class Uygulama: NSObject, NSApplicationDelegate {
    let depo = Depo()
    var panel: CentikPaneli!
    var centik = CGSize(width: 200, height: 32)
    let acikGenislik: CGFloat = 700
    let uyariGenislik: CGFloat = 600
    var pencereYukseklik: CGFloat = 820
    var disariCikti: Date?
    var sonFare = NSPoint(x: -1, y: -1)
    var sonHareket = Date()
    let disaridaKapanma: TimeInterval = 0.6 // fare panelden çıkınca
    let bostaKapanma: TimeInterval = 1.5 // fare panelde ama hiç kıpırdamıyorsa
    var izleyiciler: [Any] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        panel = CentikPaneli(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.isMovable = false
        panel.acceptsMouseMovedEvents = true
        yerlestir()
        panel.orderFrontRegardless()
        depo.basla()

        // Test: NOTCHPILOT_OLC=1 açar, 2 sn sonra ölçülen yüksekliği yazar ve çıkar.
        if ProcessInfo.processInfo.environment["NOTCHPILOT_OLC"] == "1" {
            ac()
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [self] in
                print("icerikYukseklik=\(depo.icerikYukseklik) ekran=\(panel.screen?.frame ?? .zero) centik=\(centik)")
                NSApp.terminate(nil)
            }
            return
        }
        // Test: NOTCHPILOT_RESIM=<yol.png> kapalı, açık ve uyarı görünümünü örnek isteklerle resme çizer, sonra çıkar.
        if let yol = ProcessInfo.processInfo.environment["NOTCHPILOT_RESIM"] {
            resimTesti(yol)
            return
        }

        // Fare hareketi her yerde dinlenir: çentiğe değdiği an açılır.
        let olaylar: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged,
                                              .leftMouseDown, .rightMouseDown, .scrollWheel]
        if let g = NSEvent.addGlobalMonitorForEvents(matching: olaylar, handler: { [weak self] _ in self?.fareyiIzle() }) {
            izleyiciler.append(g)
        }
        if let y = NSEvent.addLocalMonitorForEvents(matching: olaylar, handler: { [weak self] e in
            if e.type != .mouseMoved { self?.sonHareket = Date() } // tık ve kaydırma da işlem sayılır
            self?.fareyiIzle()
            return e
        }) {
            izleyiciler.append(y)
        }
        // Yedek: olay kaçarsa (ör. tam ekran geçişi) yine yakalasın.
        Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in self?.fareyiIzle() }
        // Yazı yazarken panelin dışına tıklanınca kapanır.
        if let g = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] _ in
            if let self, self.depo.acik, self.depo.yaziliyor { self.kapat() }
        }) {
            izleyiciler.append(g)
        }
        if let y = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] e in
            guard e.keyCode == 53, let self, self.depo.acik else { return e } // Esc
            self.kapat()
            return nil
        }) {
            izleyiciler.append(y)
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in self?.yerlestir() }
    }

    /// Çentikli ekranı bulur (yoksa ana ekran), pencereyi tepenin ortasına koyar.
    func yerlestir() {
        guard let ekran = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.main else { return }
        if let sol = ekran.auxiliaryTopLeftArea, let sag = ekran.auxiliaryTopRightArea {
            centik = CGSize(width: ekran.frame.width - sol.width - sag.width, height: ekran.safeAreaInsets.top)
        } else {
            centik = CGSize(width: 190, height: NSStatusBar.system.thickness)
        }
        let f = ekran.frame
        let genislik = acikGenislik + 60
        pencereYukseklik = min(f.height - 70, 900)
        panel.setFrame(NSRect(x: f.midX - genislik / 2, y: f.maxY - pencereYukseklik,
                              width: genislik, height: pencereYukseklik), display: true)
        panel.contentView = NSHostingView(rootView: kokGorunum())
        panel.ignoresMouseEvents = !depo.acik
    }

    func kokGorunum() -> KokGorunum {
        KokGorunum(depo: depo, centik: centik, acikGenislik: acikGenislik, uyariGenislik: uyariGenislik, enFazlaYukseklik: pencereYukseklik - 30)
    }

    func resimTesti(_ yol: String) {
        let ornek = #"[{"id":"1","oturum":"x","klasor":"/a/web-sitem","arac":"Bash","aciklama":"Değişiklikleri canlıya gönder","detay":"git push origin main","kesik":false,"oturumKurali":"Bash(git push:*)"},{"id":"2","oturum":"x","klasor":"/a/mobil-uygulama","ajan":"Explore","arac":"AskUserQuestion","detay":"","kesik":false,"sorular":[{"question":"Hangi stille yapalım?","header":"Stil","multiSelect":false,"options":[{"label":"Kâğıt kolaj (Önerilen)","description":"Mesaj kâğıt uçak olur"},{"label":"Metro haritası","description":"Her telefon bir durak"}]}]},{"id":"3","oturum":"x","klasor":"/a/site","arac":"Edit","detay":"/a/site/app/page.tsx\n- <h1>Merhaba</h1>\n+ <h1>Hoş geldin</h1>","kesik":false,"oturumKurali":""}]"#
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [self] in
            let istekler = (try? JSONDecoder().decode([Istek].self, from: Data(ornek.utf8))) ?? []
            if let o = depo.oturumlar.first { depo.testBaglantisi(o.oturum) }
            var kareler: [(String, () -> Void)] = [("kapali", {}), ("acik", { self.depo.acik = true })]
            for (k, i) in istekler.enumerated() { kareler.append(("uyari\(k + 1)", { self.depo.acik = false; self.depo.istekler = [i] })) }
            let pencere = NSWindow(contentRect: NSRect(x: -4000, y: 0, width: acikGenislik + 60, height: pencereYukseklik), styleMask: .borderless, backing: .buffered, defer: false)
            pencere.backgroundColor = NSColor(white: 0.82, alpha: 1)
            let gorunum = NSHostingView(rootView: kokGorunum())
            pencere.contentView = gorunum
            pencere.orderFrontRegardless()
            func ciz(_ n: Int) {
                guard n < kareler.count else { NSApp.terminate(nil); return }
                kareler[n].1()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                    if let rep = gorunum.bitmapImageRepForCachingDisplay(in: gorunum.bounds) {
                        gorunum.cacheDisplay(in: gorunum.bounds, to: rep)
                        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: yol.replacingOccurrences(of: ".png", with: "_\(kareler[n].0).png")))
                    }
                    ciz(n + 1)
                }
            }
            ciz(0)
        }
    }

    func fareyiIzle() {
        guard let ekran = panel.screen else { return }
        let fare = NSEvent.mouseLocation
        let f = ekran.frame
        // Fare çentikli ekranda mı? İkinci ekran bunun üstünde ya da yanında dursa da onun noktaları sayılmaz.
        // En üst piksel (y == maxY) çentiğe dahil.
        let ekranda = fare.x >= f.minX && fare.x <= f.maxX && fare.y >= f.minY && fare.y <= f.maxY

        // Kapalı: çentik ve iki yanındaki kanatlar.
        let yariGenislik = centik.width / 2 + KapaliCentik.kanat
        let centikte = ekranda && abs(fare.x - f.midX) <= yariGenislik && fare.y >= f.maxY - centik.height - 3

        let kipirdadi = fare != sonFare
        if kipirdadi {
            sonFare = fare
            sonHareket = Date()
        }

        let boy = depo.icerikYukseklik > 0 ? depo.icerikYukseklik : centik.height + 200
        if !depo.acik {
            if depo.uyari != nil { // izin kartı açık: yalnız kartın üstündeyken tıklama alır, altındaki pencereler etkilenmez
                let kartta = ekranda && abs(fare.x - f.midX) <= uyariGenislik / 2 && fare.y >= f.maxY - boy
                if panel.ignoresMouseEvents == kartta { panel.ignoresMouseEvents = !kartta }
                return
            }
            if !panel.ignoresMouseEvents { panel.ignoresMouseEvents = true }
            if centikte && kipirdadi { ac() } // kapandıktan sonra fare durduğu yerde açılmasın
            return
        }
        if depo.yaziliyor { return } // Esc ya da dışarı tıklama kapatır
        let panelde = ekranda && abs(fare.x - f.midX) <= acikGenislik / 2 + 8 && fare.y >= f.maxY - boy - 8
        if panelde || centikte {
            disariCikti = nil
            // İzin kartı okunurken fare kıpırdamasa da açık kalır.
            if depo.istekler.isEmpty, Date().timeIntervalSince(sonHareket) > bostaKapanma { kapat() }
        } else if let zaman = disariCikti {
            if Date().timeIntervalSince(zaman) > disaridaKapanma { kapat() }
        } else {
            disariCikti = Date()
        }
    }

    func ac() {
        depo.oturumlariOku()
        depo.acik = true
        depo.sonGorulme = Date().timeIntervalSince1970 * 1000
        panel.ignoresMouseEvents = false
        disariCikti = nil
    }

    func kapat() {
        if panel.isKeyWindow { // klavyeyi önceki uygulamaya geri ver
            panel.makeFirstResponder(nil)
            panel.orderOut(nil)
            panel.orderFrontRegardless()
        }
        depo.yaziliyor = false
        depo.acik = false
        depo.sonGorulme = Date().timeIntervalSince1970 * 1000
        panel.ignoresMouseEvents = true
        disariCikti = nil
    }
}

@main
enum Giris {
    static let uygulama = Uygulama()

    static func main() {
        NSApplication.shared.delegate = uygulama
        NSApplication.shared.run()
    }
}
