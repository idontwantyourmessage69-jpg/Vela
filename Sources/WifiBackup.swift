import Foundation

// Backup over Wi-Fi: the transfer page can download one zip holding every file in Vela's folder
// plus a full Vela backup (song details, playlists, history, settings, cover art). The zip is
// written straight onto the network a piece at a time, so the phone never needs room for a copy.
// Dropping that zip back onto the page restores it (after you confirm on the phone).

enum CRC32 {
    private static let table: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    static func update(_ crc: UInt32, with data: Data) -> UInt32 {
        var c = ~crc
        table.withUnsafeBufferPointer { table in
            data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                for byte in bytes {
                    c = table[Int((c ^ UInt32(byte)) & 0xFF)] ^ (c >> 8)
                }
            }
        }
        return ~c
    }
}

/// Writes a zip (stored: songs don't shrink, so no compression) one piece at a time.
/// Big archives (over 4 GB or 65,535 files) use Zip64, which Windows, macOS and Vela all read.
final class ZipStreamWriter {
    struct Item {
        /// Path inside the zip.
        let path: String
        let url: URL
        let size: Int
    }

    private let items: [Item]
    private var index = 0
    private var offset = 0
    private var central = Data()
    private var count = 0
    private var finished = false
    private let stamp: (time: Int, date: Int)

    // The file being written.
    private var handle: FileHandle?
    private var crc: UInt32 = 0
    private var written = 0
    private var localOffset = 0
    private var currentName = Data()

    /// Rough total, for progress.
    let estimatedSize: Int

    init(items: [Item]) {
        self.items = items
        estimatedSize = items.reduce(0) { $0 + $1.size + 46 + 30 + 16 + 2 * $1.path.utf8.count }
        let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: Date())
        stamp = (time: (parts.hour ?? 0) << 11 | (parts.minute ?? 0) << 5 | (parts.second ?? 0) / 2,
                 date: max(0, (parts.year ?? 1980) - 1980) << 9 | (parts.month ?? 1) << 5 | (parts.day ?? 1))
    }

    var bytesWritten: Int { offset }

    /// The next piece to send, or nil once the zip is complete.
    func nextChunk() -> Data? {
        while true {
            if let handle {
                let chunk = (try? handle.read(upToCount: 256 * 1024)) ?? Data()
                if !chunk.isEmpty {
                    crc = CRC32.update(crc, with: chunk)
                    written += chunk.count
                    offset += chunk.count
                    return chunk
                }
                try? handle.close()
                self.handle = nil
                return finishEntry()
            }
            if index < items.count {
                let item = items[index]
                index += 1
                guard let opened = try? FileHandle(forReadingFrom: item.url) else { continue }
                return startEntry(item, handle: opened)
            }
            if !finished {
                finished = true
                return endRecords()
            }
            return nil
        }
    }

    private func startEntry(_ item: Item, handle: FileHandle) -> Data {
        self.handle = handle
        crc = 0
        written = 0
        localOffset = offset
        currentName = Data(item.path.utf8)
        var header = Data()
        header.le32(0x0403_4B50)
        header.le16(45)                 // version needed (Zip64-aware)
        header.le16(0x0808)             // sizes follow the data; UTF-8 names
        header.le16(0)                  // stored
        header.le16(stamp.time)
        header.le16(stamp.date)
        header.le32(0)                  // CRC, size, size: in the descriptor
        header.le32(0)
        header.le32(0)
        header.le16(currentName.count)
        header.le16(0)
        header.append(currentName)
        offset += header.count
        return header
    }

    private func finishEntry() -> Data {
        var descriptor = Data()
        descriptor.le32(0x0807_4B50)
        descriptor.le32(Int(crc))
        descriptor.le32(written)
        descriptor.le32(written)
        offset += descriptor.count

        let bigOffset = localOffset >= 0xFFFF_FFFF
        var entry = Data()
        entry.le32(0x0201_4B50)
        entry.le16(45)                  // made by
        entry.le16(45)                  // needed
        entry.le16(0x0808)
        entry.le16(0)
        entry.le16(stamp.time)
        entry.le16(stamp.date)
        entry.le32(Int(crc))
        entry.le32(written)
        entry.le32(written)
        entry.le16(currentName.count)
        entry.le16(bigOffset ? 12 : 0)  // extra
        entry.le16(0)                   // comment
        entry.le16(0)                   // disk
        entry.le16(0)                   // internal attributes
        entry.le32(0)                   // external attributes
        entry.le32(bigOffset ? 0xFFFF_FFFF : localOffset)
        entry.append(currentName)
        if bigOffset {
            entry.le16(0x0001)
            entry.le16(8)
            entry.le64(localOffset)
        }
        central.append(entry)
        count += 1
        return descriptor
    }

    private func endRecords() -> Data {
        var tail = central
        let directoryOffset = offset
        let directorySize = central.count
        let needs64 = count >= 0xFFFF || directoryOffset >= 0xFFFF_FFFF || directorySize >= 0xFFFF_FFFF
        if needs64 {
            let recordOffset = directoryOffset + directorySize
            tail.le32(0x0606_4B50)
            tail.le64(44)
            tail.le16(45)
            tail.le16(45)
            tail.le32(0)
            tail.le32(0)
            tail.le64(count)
            tail.le64(count)
            tail.le64(directorySize)
            tail.le64(directoryOffset)
            tail.le32(0x0706_4B50)
            tail.le32(0)
            tail.le64(recordOffset)
            tail.le32(1)
        }
        tail.le32(0x0605_4B50)
        tail.le16(0)
        tail.le16(0)
        tail.le16(needs64 ? 0xFFFF : count)
        tail.le16(needs64 ? 0xFFFF : count)
        tail.le32(needs64 ? 0xFFFF_FFFF : directorySize)
        tail.le32(needs64 ? 0xFFFF_FFFF : directoryOffset)
        tail.le16(0)
        offset += tail.count
        return tail
    }
}

private extension Data {
    mutating func le16(_ value: Int) {
        append(UInt8(value & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
    }

    mutating func le32(_ value: Int) {
        le16(value & 0xFFFF)
        le16((value >> 16) & 0xFFFF)
    }

    mutating func le64(_ value: Int) {
        le32(value & 0xFFFF_FFFF)
        le32((value >> 32) & 0xFFFF_FFFF)
    }
}

enum WifiBackup {
    /// The Vela backup's name inside the zip; its presence marks a zip as a full backup.
    static let backupEntry = "Vela Backup.json"
    /// Everything else sits under this folder, at its path inside Vela's folder.
    static let filesPrefix = "Files/"
    /// Vela's other data (habits, smart playlists, duels, Wisp Cup), which the backup file doesn't hold.
    static let dataPrefix = "AppData/"
    static let dataFiles = ["habits.json", "ruleplaylists.json", "duels.json", "wispcup.json"]
    static var supportFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Vela", isDirectory: true)
    }

    /// The zip's contents: the backup file first, then every file in Vela's folder (except old backups).
    static func items(documents: URL, backupFile: URL) -> [ZipStreamWriter.Item] {
        let fm = FileManager.default
        var items: [ZipStreamWriter.Item] = []
        let backupSize = (try? backupFile.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        items.append(.init(path: backupEntry, url: backupFile, size: backupSize))
        for name in dataFiles {
            let url = supportFolder.appendingPathComponent(name)
            if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                items.append(.init(path: dataPrefix + name, url: url, size: size))
            }
        }

        let base = documents.standardizedFileURL.path
        let skip = BackupManager.folder.standardizedFileURL.path
        guard let enumerator = fm.enumerator(at: documents, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey],
                                             options: [.skipsHiddenFiles]) else { return items }
        while let url = enumerator.nextObject() as? URL {
            let path = url.standardizedFileURL.path
            if path == skip { enumerator.skipDescendants(); continue }
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
            if values?.isDirectory == true { continue }
            let size = values?.fileSize ?? 0
            // One file over 4 GB would need more Zip64 than this writer does; there won't be any.
            guard size < 0xFFFF_FFFF, path.hasPrefix(base + "/") else { continue }
            items.append(.init(path: filesPrefix + String(path.dropFirst(base.count + 1)), url: url, size: size))
        }
        return items
    }

    /// Is this zip a full Vela backup (rather than a zip of songs)?
    static func isBackup(_ zip: URL) -> Bool {
        guard let data = try? Data(contentsOf: zip, options: .alwaysMapped),
              let entries = try? ZipArchive.entries(of: data) else { return false }
        return entries.contains { $0.name == backupEntry }
    }

    /// Puts the backup's files back (keeping files already on the phone), restores Vela's other
    /// data files, and pulls out the backup data. Returns that file, ready for BackupManager.read,
    /// and whether other data came back (then Vela needs reopening to load it).
    static func unpack(_ zip: URL, into documents: URL) throws -> (backup: URL, restoredData: Bool) {
        try ZipArchive.unzip(zip, into: documents, skipExisting: true) { name in
            name.hasPrefix(filesPrefix) ? String(name.dropFirst(filesPrefix.count)) : nil
        }
        let data = try Data(contentsOf: zip, options: .alwaysMapped)
        let entries = try ZipArchive.entries(of: data)
        guard let entry = entries.first(where: { $0.name == backupEntry }) else {
            throw ZipArchive.ZipError.damaged
        }
        var restoredData = false
        for item in entries where item.name.hasPrefix(dataPrefix) {
            let name = String(item.name.dropFirst(dataPrefix.count))
            guard dataFiles.contains(name) else { continue }
            try ZipArchive.contents(of: item, in: data).write(to: supportFolder.appendingPathComponent(name), options: .atomic)
            restoredData = true
        }
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("restore-\(UUID().uuidString).json")
        try ZipArchive.contents(of: entry, in: data).write(to: out)
        return (out, restoredData)
    }
}
