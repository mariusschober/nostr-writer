#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation

/// A mark the author let be. When the sentence reads differently, it may be pointed at again.
public struct Meant: Codable, Equatable, Hashable, Sendable {
    public let lens: String
    /// The first 16 bytes of the SHA-256 of the sentence.
    public let sentence: Data
    public let word: String?

    public init(lens: String, fingerprint: Data, word: String?) { self.lens = lens; sentence = fingerprint; self.word = word }

    public init(lens: String, sentence: some BidirectionalCollection<UInt16>, word: String? = nil) {
        self.lens = lens; self.word = word
        let words = sentence.drop(while: TextUnit.isBlank)
        let end = words.lastIndex { !TextUnit.isBlank($0) }.map(words.index(after:)) ?? words.startIndex
        self.sentence = Data(SHA256.hash(data: NativeText.utf8(of: Array(words[..<end]))).prefix(16))
    }
}
