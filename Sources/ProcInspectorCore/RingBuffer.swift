import Foundation

/// Fixed-capacity ring buffer with overwrite-oldest semantics.
public struct CircularBuffer<Element>: Sendable where Element: Sendable {
    private var storage: [Element?]
    private var head = 0
    private var _count = 0

    public let capacity: Int

    public init(capacity: Int) {
        self.capacity = Swift.max(1, capacity)
        self.storage = [Element?](repeating: nil, count: self.capacity)
    }

    public var isEmpty: Bool { _count == 0 }
    public var isFull: Bool { _count == capacity }
    public var count: Int { _count }

    public mutating func push(_ element: Element) {
        storage[head] = element
        head = (head + 1) % capacity
        if _count < capacity { _count += 1 }
    }

    /// Oldest → newest order.
    public var elements: [Element] {
        var result = [Element]()
        result.reserveCapacity(_count)
        let start = isFull ? head : 0
        for i in 0..<_count {
            let idx = (start + i) % capacity
            if let e = storage[idx] { result.append(e) }
        }
        return result
    }

    public var latest: Element? {
        guard _count > 0 else { return nil }
        let idx = (head - 1 + capacity) % capacity
        return storage[idx]
    }

    public mutating func removeAll(keepingCapacity: Bool = true) {
        storage = keepingCapacity ? [Element?](repeating: nil, count: capacity) : []
        head = 0; _count = 0
    }
}

extension CircularBuffer: Sequence {
    public func makeIterator() -> AnyIterator<Element> {
        var items = elements
        return AnyIterator {
            items.isEmpty ? nil : items.removeFirst()
        }
    }
}
