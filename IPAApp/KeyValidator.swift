import Foundation
import Security

/// Giao thức của route GET /api/connect.php trên MISA PANEL V6.
enum KeyValidator {
    struct License {
        let maskedKey: String
        let expiration: Date

        var expirationInVietnam: String {
            let date = DateFormatter()
            date.locale = Locale(identifier: "en_US_POSIX")
            date.timeZone = TimeZone(secondsFromGMT: 7 * 3600)
            date.dateFormat = "dd/MM/yyyy HH:mm"
            return date.string(from: expiration)
        }
    }

    enum Failure: Error, Equatable {
        case input, configuration, invalid, locked, expired, limit
        case maintenance, network, server

        var message: String {
            switch self {
            case .input: return "Key phải gồm đúng 16 ký tự từ 0–9 và A–F."
            case .configuration: return "Package chưa được cấu hình đúng. Hãy liên hệ quản trị viên."
            case .invalid: return "Key không đúng hoặc thuộc Package khác."
            case .locked: return "Key này đã bị khóa. Hãy liên hệ quản trị viên."
            case .expired: return "Key đã hết hạn. Hãy gia hạn hoặc nhập key khác."
            case .limit: return "Key đã đủ số thiết bị. Hãy gỡ thiết bị cũ trên MISA PANEL."
            case .maintenance: return "Hệ thống đang bảo trì. Vui lòng thử lại sau."
            case .network: return "Không thể kết nối. Hãy kiểm tra mạng rồi thử lại."
            case .server: return "Máy chủ chưa xác nhận được key. Vui lòng thử lại sau."
            }
        }

        var rejectsKey: Bool {
            switch self {
            case .input, .invalid, .locked, .expired, .limit: return true
            default: return false
            }
        }
    }

    private struct Response: Decodable {
        let status: Bool
        let message: String?
        let expiry_date: String?
    }

    /// Không chuyển tiếp URL chứa thông tin xác thực khi máy chủ chuyển hướng.
    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 18
        return URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }()

    private static func isHex(_ text: String, count: Int) -> Bool {
        text.utf8.count == count && text.utf8.allSatisfy { byte in
            (48...57).contains(byte) || (97...102).contains(byte)
        }
    }

    static func normalize(_ input: String) throws -> String {
        let key = input.filter { !$0.isWhitespace && $0 != "-" }.lowercased()
        guard isHex(key, count: 16) else { throw Failure.input }
        return key
    }

    static func request(key: String, uuid: String, package: String) throws -> URLRequest {
        let code = try normalize(key)
        let token = package.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isHex(token, count: 32), UUID(uuidString: uuid) != nil,
              var parts = URLComponents(string: "https://misacheat.com/api/connect.php") else {
            throw Failure.configuration
        }
        parts.queryItems = [
            URLQueryItem(name: "token", value: token),
            URLQueryItem(name: "action", value: "check"),
            URLQueryItem(name: "key", value: code),
            URLQueryItem(name: "uuid", value: uuid),
            URLQueryItem(name: "platform", value: "iOS")
        ]
        guard let url = parts.url else { throw Failure.configuration }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        return request
    }

    static func decode(_ data: Data, httpCode: Int, key: String, now: Date = Date()) throws -> License {
        guard httpCode == 200, data.count <= 65536,
              let reply = try? JSONDecoder().decode(Response.self, from: data) else {
            throw Failure.server
        }
        guard reply.status else {
            switch reply.message ?? "" {
            case "Missing Package Token", "Invalid Package Token": throw Failure.configuration
            case "Key invalid for this package": throw Failure.invalid
            case "Key locked": throw Failure.locked
            case "Key expired": throw Failure.expired
            case "Max devices reached": throw Failure.limit
            case "System Maintenance": throw Failure.maintenance
            default: throw Failure.server
            }
        }
        // expiry_date là UTC. Trường expiry của Worker đã cộng sẵn 7 giờ.
        let date = DateFormatter()
        date.locale = Locale(identifier: "en_US_POSIX")
        date.timeZone = TimeZone(secondsFromGMT: 0)
        date.dateFormat = "yyyy-MM-dd HH:mm:ss"
        date.isLenient = false
        guard let value = reply.expiry_date, let expiry = date.date(from: value),
              date.string(from: expiry) == value else { throw Failure.server }
        guard expiry > now else { throw Failure.expired }
        return License(maskedKey: "•••• •••• " + String(key.suffix(4)), expiration: expiry)
    }

    static func validate(key: String, deviceID: String) async throws -> License {
        let package = Bundle.main.object(forInfoDictionaryKey: "MISAPackageToken") as? String ?? ""
        let req = try request(key: key, uuid: deviceID, package: package)
        let result: (Data, URLResponse)
        do {
            result = try await session.data(for: req)
        } catch {
            throw Failure.network
        }
        guard let http = result.1 as? HTTPURLResponse else { throw Failure.server }
        return try decode(result.0, httpCode: http.statusCode, key: key)
    }
}

/// UUID của lần cài app. Giữ nguyên cả chữ hoa và chữ thường vì D1 so sánh trực tiếp.
@MainActor
enum LicenseStore {
    // Một số bản cài không ghi được Keychain. Không ghi key ra UserDefaults.
    private static var temporary: String?
    static var sessionOnly: Bool { temporary != nil }

    static let deviceID: String = {
        let defaults = UserDefaults.standard
        if let old = defaults.string(forKey: "Saved_UDID"), UUID(uuidString: old) != nil {
            return old
        }
        let id = UUID().uuidString
        defaults.set(id, forKey: "Saved_UDID")
        return id
    }()

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.misacheat.panel.license.v1",
         kSecAttrAccount as String: deviceID]
    }

    static func read() -> String? {
        if let key = temporary { return key }
        var search = query
        search[kSecReturnData as String] = true
        search[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(search as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func save(_ key: String) {
        let values: [String: Any] = [
            kSecValueData as String: Data(key.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        var status = SecItemUpdate(query as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            for (field, value) in values { item[field] = value }
            status = SecItemAdd(item as CFDictionary, nil)
        }
        temporary = status == errSecSuccess ? nil : key
    }

    static func remove() {
        temporary = nil
        SecItemDelete(query as CFDictionary)
    }
}
