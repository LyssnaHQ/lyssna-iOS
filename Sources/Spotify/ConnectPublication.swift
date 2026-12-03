import CryptoKit
import Foundation
import zlib

@objc(LyssnaConnectPublication)
final class ConnectPublication: NSObject {
    @objc let request: NSURLRequest
    @objc let uploadData: NSData?

    private init(request: URLRequest, uploadData: Data?) {
        self.request = request as NSURLRequest
        self.uploadData = uploadData.map { $0 as NSData }
    }

    @objc static var displayName: String? {
        ConnectRouteMonitor.sharedOutput?.label ?? ConnectPreferences.deviceName
    }

    @objc @MainActor static func observeRoute() {
        _ = ConnectRouteMonitor.shared
    }

    @objc(updateRequest:uploadData:)
    static func update(_ request: NSURLRequest, uploadData: NSData?) -> ConnectPublication? {
        guard let url = request.url, request.httpMethod == "PUT", url.scheme == "https",
              url.user == nil, url.password == nil, url.port == nil,
              let host = url.host?.lowercased(),
              host == "spclient.wg.spotify.com" || host.hasSuffix("-spclient.spotify.com") else { return nil }
        let path = url.pathComponents
        guard path.count == 5, path[1...3].elementsEqual(["connect-state", "v1", "devices"]),
              !["Digest", "Content-Digest", "Repr-Digest", "Signature", "Signature-Input"].contains(where: {
                  request.value(forHTTPHeaderField: $0) != nil
              }) else { return nil }

        let receiver = ConnectRouteMonitor.sharedOutput
        guard let name = receiver?.label ?? ConnectPreferences.deviceName,
              let body = (uploadData as Data?) ?? request.httpBody,
              let coding = StateCoding(header: request.value(forHTTPHeaderField: "Content-Encoding")),
              let decoded = coding.transform(body, compress: false),
              let changed = rewrite(decoded, deviceID: path[4], name: name, receiver: receiver),
              let encoded = coding.transform(changed, compress: true) else { return nil }

        var updated = request as URLRequest
        if uploadData == nil { updated.httpBody = encoded }
        if request.value(forHTTPHeaderField: "Content-Length") != nil {
            updated.setValue(String(encoded.count), forHTTPHeaderField: "Content-Length")
        }
        if request.value(forHTTPHeaderField: "Content-MD5") != nil {
            updated.setValue(Data(Insecure.MD5.hash(data: encoded)).base64EncodedString(), forHTTPHeaderField: "Content-MD5")
        }
        return ConnectPublication(request: updated, uploadData: uploadData == nil ? nil : encoded)
    }

    private static func rewrite(_ body: Data, deviceID: String, name: String, receiver: ConnectAirPlayOutput?) -> Data? {
        // PutStateRequest.device → Device.device_info. Match the publishing phone or tablet before editing its descriptor.
        guard var state = ConnectMessage(body), let deviceBytes = state.bytes(2),
              var device = ConnectMessage(deviceBytes), let infoBytes = device.bytes(1),
              var info = ConnectMessage(infoBytes), let type = info.integer(7), [2, 3].contains(type),
              info.string(10) == deviceID, !deviceID.isEmpty else { return nil }

        var changed = info.setString(3, name)
        if let receiver {
            let previous = info.bytes(24)
            guard previous != nil || !info.contains(24),
                  var output = ConnectMessage(previous ?? Data()) else { return nil }
            var outputChanged = output.setInteger(1, 4) // AudioOutputDeviceType.AIRPLAY
            if output.setString(2, receiver.name) { outputChanged = true }
            if let model = receiver.model {
                if output.setString(3, "Apple") { outputChanged = true }
                if output.setString(4, model) { outputChanged = true }
            }
            if outputChanged {
                info.setBytes(24, output.data)
                changed = true
            }
        }
        guard changed else { return nil }
        device.setBytes(1, info.data)
        state.setBytes(2, device.data)
        state.remove(13) // Include device information in the next state update.
        return state.data
    }
}

private struct ConnectMessage {
    private struct Field {
        let number: UInt64
        let wire: UInt64
        var integer: UInt64?
        var bytes: Data?
        var raw: Data
    }

    private var fields = [Field]()

    init?(_ data: Data) {
        var cursor = 0
        func integer() -> UInt64? {
            var value: UInt64 = 0
            for shift in stride(from: 0, through: 63, by: 7) {
                guard cursor < data.count else { return nil }
                let byte = data[cursor]
                cursor += 1
                if shift == 63 && byte > 1 { return nil }
                value |= UInt64(byte & 0x7f) << shift
                if byte < 128 { return value }
            }
            return nil
        }

        while cursor < data.count {
            let start = cursor
            guard fields.count < 8_192, let key = integer(), (1...536_870_911).contains(key >> 3) else { return nil }
            var field = Field(number: key >> 3, wire: key & 7, raw: Data())
            switch field.wire {
            case 0:
                guard let value = integer() else { return nil }
                field.integer = value
            case 2:
                guard let length = integer(), length <= UInt64(data.count - cursor) else { return nil }
                let end = cursor + Int(length)
                field.bytes = data.subdata(in: cursor..<end)
                cursor = end
            case 1: cursor += 8
            case 5: cursor += 4
            default: return nil
            }
            guard cursor <= data.count else { return nil }
            field.raw = data.subdata(in: start..<cursor)
            fields.append(field)
        }
    }

    var data: Data {
        fields.reduce(into: Data()) { $0.append($1.raw) }
    }

    func contains(_ number: UInt64) -> Bool { fields.contains { $0.number == number } }

    private func field(_ number: UInt64) -> Field? {
        let matches = fields.filter { $0.number == number }
        return matches.count == 1 ? matches[0] : nil
    }

    func bytes(_ number: UInt64) -> Data? { field(number)?.bytes }
    func integer(_ number: UInt64) -> UInt64? { field(number)?.integer }
    func string(_ number: UInt64) -> String? { bytes(number).flatMap { String(data: $0, encoding: .utf8) } }

    mutating func setString(_ number: UInt64, _ value: String) -> Bool {
        guard string(number) != value else { return false }
        setBytes(number, Data(value.utf8))
        return true
    }

    mutating func setInteger(_ number: UInt64, _ value: UInt64) -> Bool {
        guard integer(number) != value else { return false }
        remove(number)
        fields.append(Field(number: number, wire: 0, integer: value, raw: Self.varint(number << 3) + Self.varint(value)))
        return true
    }

    mutating func setBytes(_ number: UInt64, _ value: Data) {
        remove(number)
        fields.append(Field(number: number, wire: 2, bytes: value,
                            raw: Self.varint(number << 3 | 2) + Self.varint(UInt64(value.count)) + value))
    }

    mutating func remove(_ number: UInt64) {
        fields.removeAll { $0.number == number }
    }

    private static func varint(_ value: UInt64) -> Data {
        var remaining = value
        var result = Data()
        while remaining > 127 {
            result.append(UInt8(remaining & 127) | 128)
            remaining >>= 7
        }
        result.append(UInt8(remaining))
        return result
    }
}

private enum StateCoding {
    case identity, gzip, deflate
    private static let limit = 2 * 1024 * 1024

    init?(header: String?) {
        switch header?.stripped.lowercased() ?? "" {
        case "", "identity": self = .identity
        case "gzip", "x-gzip": self = .gzip
        case "deflate": self = .deflate
        default: return nil
        }
    }

    func transform(_ input: Data, compress: Bool) -> Data? {
        guard !input.isEmpty, input.count <= Self.limit else { return nil }
        if self == .identity { return input }
        var stream = z_stream()
        let bits: Int32 = self == .gzip ? 31 : 15
        let size = Int32(MemoryLayout<z_stream>.size)
        let status = compress
            ? deflateInit2_(&stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, bits, 8, Z_DEFAULT_STRATEGY, zlibVersion(), size)
            : inflateInit2_(&stream, bits, zlibVersion(), size)
        guard status == Z_OK else { return nil }
        defer {
            if compress { deflateEnd(&stream) }
            else { inflateEnd(&stream) }
        }

        var input = Array(input)
        var buffer = [UInt8](repeating: 0, count: 16_384)
        return input.withUnsafeMutableBufferPointer { source -> Data? in
            stream.next_in = source.baseAddress
            stream.avail_in = uInt(source.count)
            var result = Data()
            while true {
                let before = stream.avail_in
                let code = buffer.withUnsafeMutableBufferPointer { output in
                    stream.next_out = output.baseAddress
                    stream.avail_out = uInt(output.count)
                    return compress ? zlib.deflate(&stream, Z_FINISH) : zlib.inflate(&stream, Z_NO_FLUSH)
                }
                let count = buffer.count - Int(stream.avail_out)
                guard count <= Self.limit - result.count else { return nil }
                result.append(contentsOf: buffer.prefix(count))
                if code == Z_STREAM_END { return stream.avail_in == 0 ? result : nil }
                guard code == Z_OK, count > 0 || stream.avail_in < before else { return nil }
            }
        }
    }
}
