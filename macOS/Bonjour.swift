import Foundation
import SystemConfiguration
import dnssd

// All registration, callbacks and teardown run on the main queue.
final class Bonjour {
    private var service: DNSServiceRef?
    private var remaining = [String]()
    private var current = ""
    private var generation = UUID()
    private var changed: ((String?) -> Void)?

    static let maxLength = 32

    static func valid(_ value: String) -> Bool {
        (1...maxLength).contains(value.utf8.count) && value.utf8.allSatisfy {
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0)
        }
    }

    static func defaultSuffix(_ computer: String) -> String {
        let latin = computer.applyingTransform(.toLatin,reverse:false) ?? computer
        let plain = latin.folding(options:.diacriticInsensitive,locale:Locale(identifier:"en_US_POSIX"))
        let letters = plain.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        return letters.isEmpty ? "mac" : String(letters.prefix(maxLength))
    }

    static var computerSuffix: String {
        defaultSuffix(SCDynamicStoreCopyComputerName(nil,nil) as String? ?? "Mac")
    }

    static func candidates(suffix: String, preferred: String?, local: String?) -> [String] {
        guard valid(suffix) else { return [] }
        let base = "pengremote-" + suffix.lowercased()
        let reserved = local.map { $0.lowercased() + ".local" }
        var names = (1...10).map { $0 == 1 ? base + ".local" : base + "-\($0).local" }
        names.removeAll { $0 == reserved }
        if let preferred, let index = names.firstIndex(of:preferred) {
            names.insert(names.remove(at:index),at:0)
        }
        return names
    }

    private var index: UInt32 = 0
    private var address = in_addr()

    func start(device: String, ip: String, suffix: String, preferred: String?, changed: @escaping (String?) -> Void) {
        stop()
        self.changed = changed
        index = if_nametoindex(device)
        guard index != 0, inet_pton(AF_INET,ip,&address) == 1 else { finish(); return }
        remaining = Self.candidates(suffix:suffix,preferred:preferred,local:SCDynamicStoreCopyLocalHostName(nil) as String?)
        registerNext()
    }

    func stop() {
        generation = UUID()
        if let service { DNSServiceRefDeallocate(service) }
        service = nil
        changed = nil
    }

    private func finish() {
        let notify = changed
        stop()
        notify?(nil)
    }

    private func registerNext() {
        if let service { DNSServiceRefDeallocate(service) }
        service = nil
        guard !remaining.isEmpty else { finish(); return }
        current = remaining.removeFirst()
        confirmed = false
        generation = UUID()
        let attempt = generation
        guard DNSServiceCreateConnection(&service) == 0, let service,
              DNSServiceSetDispatchQueue(service,.main) == 0 else { finish(); return }
        var record: DNSRecordRef?
        let result = DNSServiceRegisterRecord(service,&record,UInt32(kDNSServiceFlagsUnique),index,
            current + ".",UInt16(kDNSServiceType_A),UInt16(kDNSServiceClass_IN),4,&address,30,
            { _,_,_,error,context in
                guard let context else { return }
                let owner = Unmanaged<Bonjour>.fromOpaque(context).takeUnretainedValue()
                owner.handle(error)
            },Unmanaged.passUnretained(self).toOpaque())
        if result != 0 { handle(result) }
        DispatchQueue.main.asyncAfter(deadline:.now()+6) { [weak self] in
            guard let self, self.generation == attempt, !self.confirmed else { return }
            self.finish()
        }
    }

    private var confirmed = false
    private func handle(_ error: DNSServiceErrorType) {
        if error == 0 {
            confirmed = true
            changed?(current)
            return
        }
        let attempt = generation
        DispatchQueue.main.async { [weak self] in
            guard let self, self.generation == attempt else { return }
            if error == kDNSServiceErr_NameConflict {
                if self.confirmed { self.changed?(nil) }
                self.registerNext()
            } else { self.finish() }
        }
    }
}

/// Lets the iPhone app find this Mac. The service is visible only on the selected network.
final class Announcement {
    static let type = "_pengremote._tcp"
    private var service: DNSServiceRef?

    /// The record carries the address the server accepts, because the system would resolve the Mac's own name instead.
    static func record(host: String) -> Data? {
        let entry = Data("host=\(host)".utf8)
        guard entry.count <= 255 else { return nil }
        return Data([UInt8(entry.count)]) + entry
    }

    func start(device: String, name: String, host: String, port: UInt16) {
        stop()
        let index = if_nametoindex(device)
        guard index != 0, let record = Self.record(host:host) else { return }
        let result = record.withUnsafeBytes {
            DNSServiceRegister(&service,0,index,name,Self.type,nil,nil,port.bigEndian,UInt16($0.count),$0.baseAddress,
                               { _,_,_,_,_,_,_ in },nil)
        }
        guard result == 0, let service, DNSServiceSetDispatchQueue(service,.main) == 0 else { stop(); return }
    }

    func stop() {
        if let service { DNSServiceRefDeallocate(service) }
        service = nil
    }
}
