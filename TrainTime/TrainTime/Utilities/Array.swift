import Foundation

extension Array {
    /// The array with the elements at `source` moved to sit before whatever
    /// is currently at `destination`, matching SwiftUI's
    /// `move(fromOffsets:toOffset:)` without importing SwiftUI.
    func moving(fromOffsets source: IndexSet,
                toOffset destination: Int) -> Self {
        let moved = source.map { self[$0] }
        var result = self
        for index in source.reversed() {
            result.remove(at: index)
        }
        let insertion = destination - source.count(where: { $0 < destination })
        result.insert(contentsOf: moved,
                      at: insertion)
        return result
    }
}

extension Array where Element: Equatable {
    /// The array with `element` moved to `index`, which is clamped to the
    /// ends. Unchanged when `element` isn't there.
    func moving(_ element: Element,
                toIndex index: Int) -> Self {
        guard let current = firstIndex(of: element) else {
            return self
        }
        var result = self
        result.remove(at: current)
        result.insert(element,
                      at: Swift.min(Swift.max(index, 0), result.count))
        return result
    }
    /// The array with `element` moved up (negative) or down (positive) by
    /// `delta` places, stopping at the ends.
    func moving(_ element: Element,
                by delta: Int) -> Self {
        guard let current = firstIndex(of: element) else {
            return self
        }
        return moving(element,
                      toIndex: current + delta)
    }
}

extension Array where Element: Hashable {
    /// The fewest elements that have to move to turn `previous` into this
    /// order: everything outside the longest run that kept its relative
    /// order. When two answers are as small, the elements nearer the end
    /// stay put.
    func elementsMoved(from previous: Self) -> Set<Element> {
        let previousIndex = Dictionary(previous.enumerated().map { ($1, $0) },
                                       uniquingKeysWith: { first, _ in first })
        let ranks = compactMap { previousIndex[$0] }
        guard !ranks.isEmpty else {
            return []
        }
        // Longest increasing subsequence, quadratic. Favorites are few.
        var length = [Int](repeating: 1, count: ranks.count)
        var next = [Int?](repeating: nil, count: ranks.count)
        for index in ranks.indices.reversed() {
            for later in ranks.indices where later > index && ranks[later] > ranks[index] {
                // `>=` so that on a tie the later element wins, which keeps
                // the end of the list put.
                if length[later] + 1 >= length[index] {
                    length[index] = length[later] + 1
                    next[index] = later
                }
            }
        }
        let longest = length.max() ?? 0
        var cursor = length.lastIndex(of: longest)
        var kept: Set<Int> = []
        while let index = cursor {
            kept.insert(ranks[index])
            cursor = next[index]
        }
        return Set(previous.enumerated().compactMap { kept.contains($0) ? nil : $1 })
            .intersection(self)
    }
}

extension Array where Element: Comparable {
    @inlinable
    func binarySearch(_ target: Element) -> Index {
        var left = 0
        var right = count - 1
        while left <= right {
            let mid = left + (right - left) / 2
            if self[mid] == target {
                return mid
            } else if self[mid] < target {
                left = mid + 1
            } else {
                right = mid - 1
            }
        }
        return left
    }
    @inlinable
    mutating func sortedInsert(_ target: Element) {
        var left = 0
        var right = count - 1
        while left <= right {
            let mid = left + (right - left) / 2
            if self[mid] == target {
                insert(target, at: mid)
                return
            } else if self[mid] < target {
                left = mid + 1
            } else {
                right = mid - 1
            }
        }
        insert(target, at: left)
    }
}
