import Foundation

/// `#tags` written into a task's title, such as `math pset #pset`, which group tasks
/// that belong together.
///
/// A tag is a `#` at the start of the title or right after whitespace, then a letter,
/// then any run of letters, digits, `-` and `_`. `#1`, `a#b` and a lone `#` are not
/// tags, so an issue number or a stray symbol never becomes one. Tags compare without
/// regard to case and are reported lowercased.
///
/// There is no tags column: a tag is part of the title, so editing the title is editing
/// its tags, and undo, search and storage need nothing new.
public enum Tags {
    /// One tag in a title.
    public struct Occurrence: Hashable, Sendable {
        /// The name without `#`, lowercased: `#PSet` is `pset`.
        public let name: String

        /// The name without `#` as it is written: `#PSet` is `PSet`. What a page made from
        /// the tag is called (``TaskStore/pageName(_:)``).
        public let spelling: String

        /// Where the tag sits in the title, `#` included.
        public let range: Range<String.Index>
    }

    /// Every tag in `title`, in order, repeats included.
    public static func occurrences(in title: String) -> [Occurrence] {
        var result: [Occurrence] = []
        var index = title.startIndex
        var previous: Character?
        while index < title.endIndex {
            let character = title[index]
            let startsTag = character == "#" && (previous.map(\.isWhitespace) ?? true)
            if startsTag, let end = tagEnd(in: title, after: index) {
                let spelling = String(title[title.index(after: index)..<end])
                result.append(Occurrence(name: spelling.lowercased(), spelling: spelling, range: index..<end))
                previous = title[title.index(before: end)]
                index = end
                continue
            }
            previous = character
            index = title.index(after: index)
        }
        return result
    }

    /// The distinct tag names in `title`, lowercased, in the order they first appear.
    public static func names(in title: String) -> [String] {
        var seen: Set<String> = []
        return occurrences(in: title).map(\.name).filter { seen.insert($0).inserted }
    }

    /// `title` with its tags taken out, for the row to show beside its tag labels.
    ///
    /// The whitespace around each tag collapses to one space; the rest of the title keeps
    /// its own spacing. A title made of nothing but tags is returned unchanged, so a row
    /// never shows an empty title.
    public static func strippingTags(from title: String) -> String {
        let found = occurrences(in: title)
        guard !found.isEmpty else { return title }
        var pieces: [Substring] = []
        var cursor = title.startIndex
        for occurrence in found {
            pieces.append(title[cursor..<occurrence.range.lowerBound])
            cursor = occurrence.range.upperBound
        }
        pieces.append(title[cursor...])
        let kept = pieces
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return kept.isEmpty ? title : kept.joined(separator: " ")
    }

    /// Where the run of tags that ends `input` begins, or `nil` when `input` does not end
    /// with a tag.
    ///
    /// `call mom tomorrow #family #weekly` gives the index of `#family`, so the date
    /// parser can read `tomorrow` from what comes before. Only whitespace may sit between
    /// and after those tags.
    public static func trailingRunStart(in input: String) -> String.Index? {
        var start: String.Index?
        var end = input.endIndex
        while end > input.startIndex, input[input.index(before: end)].isWhitespace {
            end = input.index(before: end)
        }
        for occurrence in occurrences(in: input).reversed() {
            let gap = input[occurrence.range.upperBound..<end]
            guard gap.allSatisfy(\.isWhitespace) else { break }
            start = occurrence.range.lowerBound
            end = occurrence.range.lowerBound
        }
        return start
    }

    /// The tag a filter asks for, when the filter is exactly one tag such as `#pset`.
    ///
    /// A tag filter matches that tag and only that tag, so `#pset` does not also show
    /// `#psets`. Anything else is ordinary text search.
    public static func query(_ filter: String) -> String? {
        let trimmed = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        let found = occurrences(in: trimmed)
        guard found.count == 1, found[0].range == trimmed.startIndex..<trimmed.endIndex else { return nil }
        return found[0].name
    }

    /// The end of a tag whose `#` is at `hash`, or `nil` when no tag starts there.
    private static func tagEnd(in title: String, after hash: String.Index) -> String.Index? {
        let first = title.index(after: hash)
        guard first < title.endIndex, title[first].isLetter else { return nil }
        var end = title.index(after: first)
        while end < title.endIndex, isTagCharacter(title[end]) {
            end = title.index(after: end)
        }
        return end
    }

    private static func isTagCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || character == "-" || character == "_"
    }
}

extension Task {
    /// This task's tags, lowercased and without `#`. See ``Tags``.
    public var tags: [String] { Tags.names(in: title) }
}
