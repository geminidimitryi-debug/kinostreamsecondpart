import UIKit
import CryptoKit

final class PosterCache: @unchecked Sendable {
    static let shared = PosterCache()

    private let memoryCache = NSCache<NSString, UIImage>()
    private let fileManager = FileManager.default
    private let cacheDirectory: URL
    private let ioQueue = DispatchQueue(label: "com.kinostream.postercache.io", qos: .utility)

    private init() {
        memoryCache.countLimit = 300
        memoryCache.totalCostLimit = 80 * 1024 * 1024 // ~80 МБ в RAM

        let caches = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        cacheDirectory = caches.appendingPathComponent("PosterCache", isDirectory: true)
        try? fileManager.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
    }

    /// Мгновенное чтение из RAM (без задержки и мерцания)
    func memoryImage(for url: URL) -> UIImage? {
        memoryCache.object(forKey: url.absoluteString as NSString)
    }

    /// Проверяет RAM -> Диск -> Сеть (и сохраняет на диск)
    func loadImage(for url: URL) async -> UIImage? {
        let key = url.absoluteString as NSString
        if let mem = memoryCache.object(forKey: key) {
            return mem
        }

        let fileURL = diskURL(for: url)

        // 1. Читаем с диска устройства
        if let diskImage = await readFromDisk(fileURL: fileURL) {
            let cost = Int(diskImage.size.width * diskImage.size.height * diskImage.scale)
            memoryCache.setObject(diskImage, forKey: key, cost: cost)
            return diskImage
        }

        // 2. Скачиваем один раз и сохраняем на диск
        var request = URLRequest(url: url)
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 15
        request.cachePolicy = .returnCacheDataElseLoad

        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let image = UIImage(data: data),
              image.size.width >= 100 && image.size.height >= 100 else {
            return nil
        }

        let cost = Int(image.size.width * image.size.height * image.scale)
        memoryCache.setObject(image, forKey: key, cost: cost)

        ioQueue.async { [fileManager] in
            try? data.write(to: fileURL, options: .atomic)
            _ = fileManager
        }

        return image
    }

    private func readFromDisk(fileURL: URL) async -> UIImage? {
        await withCheckedContinuation { continuation in
            ioQueue.async {
                guard let data = try? Data(contentsOf: fileURL),
                      let img = UIImage(data: data) else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: img)
            }
        }
    }

    private func diskURL(for url: URL) -> URL {
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return cacheDirectory.appendingPathComponent("\(hex).img")
    }
}