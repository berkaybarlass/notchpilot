// Köprü: Claude oturumlarıyla (notchpilot modu) konuşan Unix soketi.
// POST /bekle  oturumun uzun beklemesi; çentikte yazılan prompt buradan döner.
// POST /izin   izin sorusu; kullanıcı düğmeye basınca cevap döner.
// POST /iptal  soru terminalde cevaplandı, kart kalkar.
// Soket yalnız bu kullanıcıya açıktır (0600); ağ bağlantısı kabul edilmez.

import Darwin
import Foundation

struct SoruSecenek: Decodable, Hashable {
    let label: String
    let description: String?
}

struct Soru: Decodable, Hashable {
    let question: String
    let header: String?
    let options: [SoruSecenek]
    let multiSelect: Bool?
}

/// Çentikte cevap bekleyen izin ya da soru.
struct Istek: Decodable, Identifiable {
    let id: String
    let oturum: String
    let klasor: String
    let ajan: String?
    let arac: String
    let aciklama: String?
    let detay: String
    let kesik: Bool
    let oturumKurali: String?
    let sorular: [Soru]?

    var proje: String { (klasor as NSString).lastPathComponent }
}

final class Kopru {
    var istekGeldi: (Istek) -> Void = { _ in }
    var istekKapandi: (String) -> Void = { _ in }
    var oturumBagli: (String) -> Void = { _ in }

    static let varsayilanYol = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/notchpilot/notchpilot.sock").path
    private let yol: String

    init(yol: String = Kopru.varsayilanYol) { self.yol = yol }

    private let kuyruk = DispatchQueue(label: "notchpilot.kopru") // aşağıdaki bütün durum bu kuyrukta
    private let baglantilar = DispatchQueue(label: "notchpilot.baglanti", attributes: .concurrent)
    private var bekleyenOturum: [String: (fd: Int32, sira: Int)] = [:]
    private var bekleyenIzin: [String: Int32] = [:]
    private var promptlar: [String: [String]] = [:]
    private var kopmaIzleyici: [Int32: DispatchSourceRead] = [:]
    private var sira = 0

    func basla() {
        signal(SIGPIPE, SIG_IGN)
        try? FileManager.default.createDirectory(atPath: (yol as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        unlink(yol)
        let dinleyen = socket(AF_UNIX, SOCK_STREAM, 0)
        guard dinleyen >= 0 else { return }
        var adres = sockaddr_un()
        adres.sun_family = sa_family_t(AF_UNIX)
        let sigar = withUnsafeMutableBytes(of: &adres.sun_path) { yer -> Bool in
            let bayt = Array(yol.utf8)
            guard bayt.count < yer.count else { return false }
            yer.copyBytes(from: bayt)
            return true
        }
        guard sigar else { return }
        let eskiMaske = umask(0o177)
        let bagli = withUnsafePointer(to: &adres) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(dinleyen, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        umask(eskiMaske)
        guard bagli == 0, listen(dinleyen, 16) == 0 else { return }
        Thread.detachNewThread { [weak self] in
            while true {
                let fd = accept(dinleyen, nil, nil)
                if fd < 0 { if errno == EINTR || errno == ECONNABORTED { continue } else { return } }
                var kim: uid_t = 0, grup: gid_t = 0
                guard getpeereid(fd, &kim, &grup) == 0, kim == getuid() else { close(fd); continue }
                self?.baglantilar.async { self?.karsila(fd) }
            }
        }
    }

    // MARK: Uygulamadan gelenler

    func promptGonder(_ oturum: String, _ metin: String) {
        kuyruk.async { [self] in
            promptlar[oturum, default: []].append(metin)
            promptBosalt(oturum)
        }
    }

    func cevapla(_ id: String, _ govde: [String: Any]) {
        kuyruk.async { [self] in
            guard let fd = bekleyenIzin.removeValue(forKey: id) else { return }
            izlemeyiBirak(fd)
            yaz(fd, govde)
        }
    }

    // MARK: Bağlantı

    private func karsila(_ fd: Int32) {
        guard let (yol, govde) = oku(fd) else { close(fd); return }
        kuyruk.async { [self] in
            switch yol {
            case "/bekle":
                guard let o = (try? JSONSerialization.jsonObject(with: govde) as? [String: Any])?["oturum"] as? String else { close(fd); return }
                sira += 1
                let bu = sira
                if let eski = bekleyenOturum[o] { yaz(eski.fd, [:]) }
                bekleyenOturum[o] = (fd, bu)
                DispatchQueue.main.async { self.oturumBagli(o) }
                promptBosalt(o)
                kuyruk.asyncAfter(deadline: .now() + 25) { [self] in
                    if let b = bekleyenOturum[o], b.sira == bu {
                        bekleyenOturum[o] = nil
                        yaz(b.fd, [:])
                    }
                }
            case "/izin":
                guard let istek = try? JSONDecoder().decode(Istek.self, from: govde) else { close(fd); return }
                bekleyenIzin[istek.id] = fd
                kopmayiIzle(fd, istek.id)
                DispatchQueue.main.async { self.istekGeldi(istek) }
            case "/iptal":
                if let id = (try? JSONSerialization.jsonObject(with: govde) as? [String: Any])?["id"] as? String {
                    if let bekleyen = bekleyenIzin.removeValue(forKey: id) {
                        izlemeyiBirak(bekleyen)
                        yaz(bekleyen, ["karar": "iptal"])
                    }
                    DispatchQueue.main.async { self.istekKapandi(id) }
                }
                yaz(fd, [:])
            default:
                close(fd)
            }
        }
    }

    private func promptBosalt(_ oturum: String) {
        guard let b = bekleyenOturum[oturum], let ilk = promptlar[oturum]?.first else { return }
        bekleyenOturum[oturum] = nil
        if yaz(b.fd, ["prompt": ilk]) { promptlar[oturum]?.removeFirst() } // yazılamadıysa sonraki bağlantıda yeniden denenir
    }

    /// Oturum kapanırsa (bağlantı koparsa) kart da kalkar.
    private func kopmayiIzle(_ fd: Int32, _ id: String) {
        let kaynak = DispatchSource.makeReadSource(fileDescriptor: fd, queue: kuyruk)
        kaynak.setEventHandler { [self] in
            var b: UInt8 = 0
            if recv(fd, &b, 1, MSG_PEEK | MSG_DONTWAIT) == 0, bekleyenIzin[id] == fd {
                bekleyenIzin[id] = nil
                izlemeyiBirak(fd)
                close(fd)
                DispatchQueue.main.async { self.istekKapandi(id) }
            }
        }
        kopmaIzleyici[fd] = kaynak
        kaynak.resume()
    }

    private func izlemeyiBirak(_ fd: Int32) { kopmaIzleyici.removeValue(forKey: fd)?.cancel() }

    // MARK: Küçük HTTP

    private func oku(_ fd: Int32) -> (String, Data)? {
        var sure = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &sure, socklen_t(MemoryLayout<timeval>.size))
        var veri = Data()
        var parca = [UInt8](repeating: 0, count: 65536)
        let son = Data("\r\n\r\n".utf8)
        while veri.count < 1_000_000 {
            if let r = veri.range(of: son) {
                let satirlar = String(decoding: veri[..<r.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
                let ilk = satirlar[0].split(separator: " ")
                guard ilk.count >= 2, ilk[0] == "POST" else { return nil }
                let uzunluk = satirlar.compactMap { s -> Int? in
                    let p = s.split(separator: ":", maxSplits: 1)
                    return p.count == 2 && p[0].lowercased() == "content-length" ? Int(p[1].trimmingCharacters(in: .whitespaces)) : nil
                }.first ?? 0
                if veri.count - r.upperBound >= uzunluk { return (String(ilk[1]), Data(veri[r.upperBound...].prefix(uzunluk))) }
            }
            let n = recv(fd, &parca, parca.count, 0)
            if n <= 0 { return nil }
            veri.append(contentsOf: parca[0..<n])
        }
        return nil
    }

    @discardableResult
    private func yaz(_ fd: Int32, _ govde: [String: Any]) -> Bool {
        defer { close(fd) }
        guard let g = try? JSONSerialization.data(withJSONObject: govde) else { return false }
        var veri = Data("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(g.count)\r\nConnection: close\r\n\r\n".utf8)
        veri.append(g)
        return veri.withUnsafeBytes { yer in
            var kalan = yer.count, konum = 0
            while kalan > 0 {
                let n = send(fd, yer.baseAddress! + konum, kalan, 0)
                if n <= 0 { return false }
                konum += n
                kalan -= n
            }
            return true
        }
    }
}
