import CryptoKit
import Foundation

/// The ID an export file is sent with, saved before the upload starts. If the answer never arrives, sending the
/// same file with the same choices again uses the same ID, even after a relaunch, and the server returns the
/// import it already has instead of running it twice. Forgotten once the import has a definite outcome.
struct ImportUploadKey {
    let source: String
    let defaults: UserDefaults

    private var idKey: String { "\(source)Import.uploadId" }
    private var requestKey: String { "\(source)Import.uploadRequest" }

    func id(fileData: Data, mode: ImportMode, answers: [String: String] = [:]) -> UUID {
        var hash = SHA256()
        hash.update(data: fileData)
        hash.update(data: Data(mode.rawValue.utf8))
        for (name, answer) in answers.sorted(by: { $0.key < $1.key }) {
            hash.update(data: Data("\n\(name)\n\(answer)".utf8))
        }
        let request = hash.finalize().map { String(format: "%02x", $0) }.joined()
        if defaults.string(forKey: requestKey) == request,
           let id = defaults.string(forKey: idKey).flatMap(UUID.init(uuidString:)) {
            return id
        }
        let id = UUID()
        defaults.set(id.uuidString, forKey: idKey)
        defaults.set(request, forKey: requestKey)
        return id
    }

    func forget() {
        defaults.removeObject(forKey: idKey)
        defaults.removeObject(forKey: requestKey)
    }
}
