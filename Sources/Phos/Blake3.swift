import Foundation

/// 纯 Swift 零依赖 BLAKE3 (256-bit) 实现，供 Cloudflare Pages Direct Upload 资产哈希使用。
enum Blake3 {
    static let blockLen = 64
    static let chunkLen = 1024
    static let outLen = 32

    private static let iv: [UInt32] = [
        0x6A09E667, 0xBB67AE85, 0x3C6EF372, 0xA54FF53A,
        0x510E527F, 0x9B05688C, 0x1F83D9AB, 0x5BE0CD19
    ]

    private static let msgPermutation: [Int] = [
        2, 6, 3, 10, 7, 0, 4, 13, 1, 11, 12, 5, 9, 14, 15, 8
    ]

    private static let flagChunkStart: UInt32 = 1 << 0
    private static let flagChunkEnd: UInt32 = 1 << 1
    private static let flagParent: UInt32 = 1 << 2
    private static let flagRoot: UInt32 = 1 << 3

    private static func g(_ state: inout [UInt32], _ a: Int, _ b: Int, _ c: Int, _ d: Int, _ mx: UInt32, _ my: UInt32) {
        state[a] = state[a] &+ state[b] &+ mx
        state[d] = (state[d] ^ state[a]).rotatedRight(by: 16)
        state[c] = state[c] &+ state[d]
        state[b] = (state[b] ^ state[c]).rotatedRight(by: 12)
        state[a] = state[a] &+ state[b] &+ my
        state[d] = (state[d] ^ state[a]).rotatedRight(by: 8)
        state[c] = state[c] &+ state[d]
        state[b] = (state[b] ^ state[c]).rotatedRight(by: 7)
    }

    private static func round(_ state: inout [UInt32], _ m: [UInt32]) {
        // Columns
        g(&state, 0, 4, 8, 12, m[0], m[1])
        g(&state, 1, 5, 9, 13, m[2], m[3])
        g(&state, 2, 6, 10, 14, m[4], m[5])
        g(&state, 3, 7, 11, 15, m[6], m[7])
        // Diagonals
        g(&state, 0, 5, 10, 15, m[8], m[9])
        g(&state, 1, 6, 11, 12, m[10], m[11])
        g(&state, 2, 7, 8, 13, m[12], m[13])
        g(&state, 3, 4, 9, 14, m[14], m[15])
    }

    private static func permute(_ m: inout [UInt32]) {
        var permuted = [UInt32](repeating: 0, count: 16)
        for i in 0..<16 {
            permuted[i] = m[msgPermutation[i]]
        }
        m = permuted
    }

    private static func wordsFromLittleEndianBytes(_ bytes: [UInt8]) -> [UInt32] {
        var words = [UInt32](repeating: 0, count: 16)
        let count = min(bytes.count, blockLen)
        for i in 0..<16 {
            let base = i * 4
            guard base < count else { break }
            let b0 = UInt32(bytes[base])
            let b1 = base + 1 < count ? UInt32(bytes[base + 1]) << 8 : 0
            let b2 = base + 2 < count ? UInt32(bytes[base + 2]) << 16 : 0
            let b3 = base + 3 < count ? UInt32(bytes[base + 3]) << 24 : 0
            words[i] = b0 | b1 | b2 | b3
        }
        return words
    }

    private static func compress(
        chainingValue: [UInt32],
        blockWords: [UInt32],
        counter: UInt64,
        blockLen: UInt32,
        flags: UInt32
    ) -> [UInt32] {
        var state: [UInt32] = [
            chainingValue[0], chainingValue[1], chainingValue[2], chainingValue[3],
            chainingValue[4], chainingValue[5], chainingValue[6], chainingValue[7],
            iv[0], iv[1], iv[2], iv[3],
            UInt32(truncatingIfNeeded: counter),
            UInt32(truncatingIfNeeded: counter >> 32),
            blockLen,
            flags
        ]
        var block = blockWords
        round(&state, block); permute(&block)
        round(&state, block); permute(&block)
        round(&state, block); permute(&block)
        round(&state, block); permute(&block)
        round(&state, block); permute(&block)
        round(&state, block); permute(&block)
        round(&state, block)

        for i in 0..<8 {
            state[i] ^= state[i + 8]
            state[i + 8] ^= chainingValue[i]
        }
        return state
    }

    private static func first8Words(_ words: [UInt32]) -> [UInt32] {
        Array(words.prefix(8))
    }

    private struct Output {
        let inputChainingValue: [UInt32]
        let blockWords: [UInt32]
        let counter: UInt64
        let blockLen: UInt32
        let flags: UInt32

        func chainingValue() -> [UInt32] {
            first8Words(compress(
                chainingValue: inputChainingValue,
                blockWords: blockWords,
                counter: counter,
                blockLen: blockLen,
                flags: flags
            ))
        }

        func rootOutputBytes(length: Int) -> Data {
            var out = Data()
            out.reserveCapacity(length)
            var outputBlockCounter: UInt64 = 0
            while out.count < length {
                let words = compress(
                    chainingValue: inputChainingValue,
                    blockWords: blockWords,
                    counter: outputBlockCounter,
                    blockLen: blockLen,
                    flags: flags | flagRoot
                )
                for word in words {
                    if out.count >= length { break }
                    let le = word.littleEndian
                    withUnsafeBytes(of: le) { raw in
                        let remain = length - out.count
                        out.append(contentsOf: raw.prefix(remain))
                    }
                }
                outputBlockCounter &+= 1
            }
            return out
        }
    }

    private struct ChunkState {
        var chainingValue: [UInt32]
        var chunkCounter: UInt64
        var block: [UInt8] = [UInt8](repeating: 0, count: blockLen)
        var blockLenUsed: Int = 0
        var blocksCompressed: Int = 0
        var flags: UInt32

        var length: Int {
            Blake3.blockLen * blocksCompressed + blockLenUsed
        }

        private var startFlag: UInt32 {
            blocksCompressed == 0 ? flagChunkStart : 0
        }

        mutating func update(_ input: UnsafeBufferPointer<UInt8>, range: inout Range<Int>) {
            while range.lowerBound < range.upperBound {
                if blockLenUsed == Blake3.blockLen {
                    let words = wordsFromLittleEndianBytes(block)
                    chainingValue = first8Words(compress(
                        chainingValue: chainingValue,
                        blockWords: words,
                        counter: chunkCounter,
                        blockLen: UInt32(Blake3.blockLen),
                        flags: flags | startFlag
                    ))
                    blocksCompressed += 1
                    block = [UInt8](repeating: 0, count: Blake3.blockLen)
                    blockLenUsed = 0
                }
                let want = Blake3.blockLen - blockLenUsed
                let take = min(want, range.upperBound - range.lowerBound)
                for i in 0..<take {
                    block[blockLenUsed + i] = input[range.lowerBound + i]
                }
                blockLenUsed += take
                range = (range.lowerBound + take)..<range.upperBound
            }
        }

        func output() -> Output {
            let words = wordsFromLittleEndianBytes(block)
            return Output(
                inputChainingValue: chainingValue,
                blockWords: words,
                counter: chunkCounter,
                blockLen: UInt32(blockLenUsed),
                flags: flags | startFlag | flagChunkEnd
            )
        }
    }

    private static func parentOutput(leftCV: [UInt32], rightCV: [UInt32], keyWords: [UInt32], flags: UInt32) -> Output {
        var blockWords = [UInt32](repeating: 0, count: 16)
        for i in 0..<8 {
            blockWords[i] = leftCV[i]
            blockWords[i + 8] = rightCV[i]
        }
        return Output(
            inputChainingValue: keyWords,
            blockWords: blockWords,
            counter: 0,
            blockLen: UInt32(blockLen),
            flags: flagParent | flags
        )
    }

    private static func parentCV(leftCV: [UInt32], rightCV: [UInt32], keyWords: [UInt32], flags: UInt32) -> [UInt32] {
        parentOutput(leftCV: leftCV, rightCV: rightCV, keyWords: keyWords, flags: flags).chainingValue()
    }

    struct Hasher {
        private var chunkState: ChunkState
        private let keyWords: [UInt32]
        private var cvStack: [[UInt32]] = []
        private let flags: UInt32

        init() {
            self.keyWords = iv
            self.flags = 0
            self.chunkState = ChunkState(chainingValue: iv, chunkCounter: 0, flags: 0)
        }

        private mutating func addChunkChainingValue(_ newCV: [UInt32], totalChunks: UInt64) {
            var cv = newCV
            var count = totalChunks
            while count & 1 == 0 {
                let left = cvStack.removeLast()
                cv = parentCV(leftCV: left, rightCV: cv, keyWords: keyWords, flags: flags)
                count >>= 1
            }
            cvStack.append(cv)
        }

        mutating func update(_ data: Data) {
            guard !data.isEmpty else { return }
            data.withUnsafeBytes { raw in
                let bytes = raw.bindMemory(to: UInt8.self)
                var range = 0..<bytes.count
                while range.lowerBound < range.upperBound {
                    if chunkState.length == Blake3.chunkLen {
                        let chunkCV = chunkState.output().chainingValue()
                        let totalChunks = chunkState.chunkCounter + 1
                        addChunkChainingValue(chunkCV, totalChunks: totalChunks)
                        chunkState = ChunkState(chainingValue: keyWords, chunkCounter: totalChunks, flags: flags)
                    }
                    let want = Blake3.chunkLen - chunkState.length
                    let take = min(want, range.upperBound - range.lowerBound)
                    var slice = range.lowerBound..<(range.lowerBound + take)
                    chunkState.update(bytes, range: &slice)
                    range = (range.lowerBound + take)..<range.upperBound
                }
            }
        }

        func finalize(outputLength: Int = Blake3.outLen) -> Data {
            var output = chunkState.output()
            var remaining = cvStack.count
            while remaining > 0 {
                remaining -= 1
                output = parentOutput(
                    leftCV: cvStack[remaining],
                    rightCV: output.chainingValue(),
                    keyWords: keyWords,
                    flags: flags
                )
            }
            return output.rootOutputBytes(length: outputLength)
        }
    }

    static func hash(_ data: Data, outputLength: Int = outLen) -> Data {
        var hasher = Hasher()
        hasher.update(data)
        return hasher.finalize(outputLength: outputLength)
    }

    static func hashHex(_ data: Data, outputLength: Int = outLen) -> String {
        let digest = hash(data, outputLength: outputLength)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Cloudflare Pages Direct Upload 资产哈希：BLAKE3(base64(bytes) + extWithoutDot).prefix(32)
    static func cloudflarePagesAssetHash(data: Data, pathExtension: String) -> String {
        let stripped = pathExtension.hasPrefix(".") ? String(pathExtension.dropFirst()) : pathExtension
        let ext = stripped.lowercased()
        var hasher = Hasher()
        hasher.update(data.base64EncodedData())
        if !ext.isEmpty {
            hasher.update(Data(ext.utf8))
        }
        return String(hasher.finalize(outputLength: outLen).map { String(format: "%02x", $0) }.joined().prefix(32))
    }
}

private extension UInt32 {
    func rotatedRight(by count: UInt32) -> UInt32 {
        (self >> count) | (self << (32 - count))
    }
}
