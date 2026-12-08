// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-metadata-image

import Foundation

/// An IPTC-IIM block: its datasets in file order, each `0x1C`, record, number, length, data.
struct IIMBlock: Equatable {
    struct DataSet: Equatable {
        let record: UInt8
        let number: UInt8
        let data: Data
    }

    enum ParseError: Error {
        case truncated
    }

    var dataSets: [DataSet]

    /// Stops at the first byte that does not start a dataset, which is where the padding begins.
    init(_ data: Data) throws {
        let bytes = [UInt8](data)
        var dataSets: [DataSet] = []
        var index = 0

        while index + 5 <= bytes.count, bytes[index] == 0x1C {
            var length = Int(bytes[index + 3]) << 8 | Int(bytes[index + 4])
            var start = index + 5

            // Extended length: the low 15 bits count the bytes holding the real length.
            if length & 0x8000 != 0 {
                let width = length & 0x7FFF
                guard width <= 4, start + width <= bytes.count else { throw ParseError.truncated }
                length = bytes[start ..< start + width].reduce(0) { $0 << 8 | Int($1) }
                start += width
            }

            guard start + length <= bytes.count else { throw ParseError.truncated }

            dataSets.append(DataSet(record: bytes[index + 1], number: bytes[index + 2], data: Data(bytes[start ..< start + length])))
            index = start + length
        }

        self.dataSets = dataSets
    }

    var encoded: Data {
        var data = Data()

        for dataSet in dataSets {
            data.append(contentsOf: [0x1C, dataSet.record, dataSet.number])

            if dataSet.data.count < 0x8000 {
                data.append(contentsOf: [UInt8(dataSet.data.count >> 8), UInt8(dataSet.data.count & 0xFF)])
            } else {
                data.append(contentsOf: [0x80, 0x04])
                data.append(contentsOf: (0 ..< 4).reversed().map { UInt8(truncatingIfNeeded: dataSet.data.count >> (8 * $0)) })
            }

            data.append(dataSet.data)
        }

        return data
    }

    /// Whether record 1's CodedCharacterSet (1:90) declares UTF-8, `ESC % G`.
    var isUTF8: Bool {
        dataSets.contains { $0.record == 1 && $0.number == 90 && $0.data == Self.utf8Marker }
    }

    private static let utf8Marker = Data([0x1B, 0x25, 0x47])

    /// The text of every record 2 dataset `number`, in file order.
    func strings(_ number: UInt8) -> [String] {
        dataSets.filter { $0.record == 2 && $0.number == number }.compactMap { dataSet in
            let data = dataSet.data.prefix { $0 != 0 }
            let text = isUTF8
                ? String(data: data, encoding: .utf8)
                : String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
            return text.flatMap { $0.isEmpty ? nil : $0 }
        }
    }

    /// Replaces record 2 dataset `number` with one dataset per value, where the first of them was,
    /// or after the last record 2 dataset when there was none. No values removes it. Non-ASCII text
    /// declares UTF-8 when nothing in the block is already in another encoding.
    mutating func set(_ number: UInt8, to values: [String]) {
        let isTarget = { (dataSet: DataSet) in dataSet.record == 2 && dataSet.number == number }
        let position = dataSets.firstIndex(where: isTarget)
            ?? dataSets.lastIndex(where: { $0.record == 2 }).map { $0 + 1 }
            ?? dataSets.count

        let before = dataSets[..<position].filter { !isTarget($0) }
        let after = dataSets[position...].filter { !isTarget($0) }

        if !isUTF8, values.contains(where: { $0.unicodeScalars.contains { !$0.isASCII } }),
           !dataSets.contains(where: { $0.data.contains { $0 >= 0x80 } })
        {
            declareUTF8()
            return set(number, to: values)
        }

        let encoding: String.Encoding = isUTF8 ? .utf8 : .isoLatin1
        let added = values.map { value in
            DataSet(record: 2, number: number, data: value.data(using: encoding, allowLossyConversion: true) ?? Data())
        }

        dataSets = Array(before) + added + Array(after)
    }

    private mutating func declareUTF8() {
        dataSets.removeAll { $0.record == 1 && $0.number == 90 }
        let position = dataSets.lastIndex(where: { $0.record == 1 }).map { $0 + 1 } ?? 0
        dataSets.insert(DataSet(record: 1, number: 90, data: Self.utf8Marker), at: position)
    }
}
