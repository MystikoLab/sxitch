import Foundation

/// The sequence swatches are laid out in.
enum SwatchOrder: String, CaseIterable {
    case alphabetical, appOrder

    var displayName: String {
        switch self {
        case .alphabetical: "Alphabetical"
        case .appOrder: "App Order"
        }
    }
}

/// Options of the Swatches layout.
enum SwatchSettings {
    static let showHeaderKey = "swatchShowHeader"
    static let orderKey = "swatchOrder"

    static let defaults: [String: Any] = [
        showHeaderKey: true,
        orderKey: SwatchOrder.alphabetical.rawValue,
    ]

    static var order: SwatchOrder {
        UserDefaults.standard.string(forKey: orderKey).flatMap(SwatchOrder.init) ?? .alphabetical
    }
}

/// Apps whose names share the character to type next.
struct SwatchGroup<Item> {
    /// Everything typed once this group is picked: "s", or "sa" after an S.
    let prefix: String
    /// The key to press next, the last letter of `prefix`.
    let label: String
    var items: [Item]
}

/// The letters that share one strip.
struct Swatch<Item>: Identifiable {
    let groups: [SwatchGroup<Item>]
    /// What was typed when it was made. In the ID, because "s" typed in full
    /// and the letter S are different swatches.
    let typed: String

    var items: [Item] {
        groups.flatMap(\.items)
    }

    var id: String {
        "\(typed)|\(groups.first?.prefix ?? "")"
    }
}

/// Splits apps into swatches. The layout, the selection and the reveal all go
/// through here so they agree on the order.
enum SwatchGrouping {
    static let maxSwatches = 5
    /// Apps per swatch to aim for; raised only when that takes too many.
    private static let preferredSize = 3

    static func swatches<Item>(
        _ items: [Item],
        typed: String,
        order: SwatchOrder = SwatchSettings.order,
        name: (Item) -> String
    ) -> [Swatch<Item>] {
        let groups = groups(items, typed: typed, order: order, name: name)
        return pack(groups.map(\.items.count)).map { indices in
            Swatch(groups: indices.map { groups[$0] }, typed: typed.typedMatchKey)
        }
    }

    /// The items in the order the swatches show them.
    static func arranged<Item>(_ items: [Item], typed: String, name: (Item) -> String) -> [Item] {
        swatches(items, typed: typed, name: name).flatMap(\.items)
    }

    private static func groups<Item>(
        _ items: [Item], typed: String, order: SwatchOrder, name: (Item) -> String
    ) -> [SwatchGroup<Item>] {
        let prefix = typed.typedMatchKey
        var groups: [SwatchGroup<Item>] = []
        var indices: [String: Int] = [:]
        for item in items {
            // No next character: the name is typed in full, Return picks it.
            let next = name(item).lowercased().nextTypedCharacter(afterTyped: prefix.count).map(String.init)
            let extended = prefix + (next ?? "")
            if let index = indices[extended] {
                groups[index].items.append(item)
            } else {
                indices[extended] = groups.count
                groups.append(SwatchGroup(prefix: extended, label: next?.uppercased() ?? "↩", items: [item]))
            }
        }
        if order == .alphabetical {
            groups.sort { $0.prefix.localizedStandardCompare($1.prefix) == .orderedAscending }
        }
        return groups
    }

    // MARK: Packing

    /// Shares groups of the given sizes out over as few swatches as possible,
    /// as indices. A group is never split, so one that is over the size by
    /// itself gets a larger swatch.
    static func pack(_ sizes: [Int]) -> [[Int]] {
        guard !sizes.isEmpty else { return [] }
        var limit = preferredSize
        while true {
            let packed = packed(sizes, limit: limit)
            if packed.count <= maxSwatches {
                return packed
            }
            limit += 1
        }
    }

    /// Keeps the groups in order, unless mixing them saves a swatch.
    private static func packed(_ sizes: [Int], limit: Int) -> [[Int]] {
        let mixed = mixed(sizes, limit: limit)
        var count = 0
        var room = 0
        for size in sizes {
            if count == 0 || size > room {
                count += 1
                room = limit
            }
            room -= size
        }
        return mixed.count < count ? mixed : inOrder(sizes, swatches: count, limit: limit)
    }

    /// Largest groups first, each into the fullest swatch that has room.
    private static func mixed(_ sizes: [Int], limit: Int) -> [[Int]] {
        var bins: [(indices: [Int], total: Int)] = []
        for index in sizes.indices.sorted(by: { (-sizes[$0], $0) < (-sizes[$1], $1) }) {
            let fitting = bins.indices.filter { bins[$0].total + sizes[index] <= limit }
            if let bin = fitting.max(by: { bins[$0].total < bins[$1].total }) {
                bins[bin].indices.append(index)
                bins[bin].total += sizes[index]
            } else {
                bins.append(([index], sizes[index]))
            }
        }
        return bins.map { $0.indices.sorted() }.sorted { $0[0] < $1[0] }
    }

    /// Cuts the groups into `swatches` runs of sizes as equal as possible.
    private static func inOrder(_ sizes: [Int], swatches: Int, limit: Int) -> [[Int]] {
        // best[end]: the most even way to cut the first `end` groups so far.
        var best: [(cost: Int, cuts: [Range<Int>])?] = Array(repeating: nil, count: sizes.count + 1)
        best[0] = (0, [])
        for _ in 0 ..< swatches {
            var next: [(cost: Int, cuts: [Range<Int>])?] = Array(repeating: nil, count: sizes.count + 1)
            for start in sizes.indices {
                guard let before = best[start] else { continue }
                var total = 0
                for end in (start + 1) ... sizes.count {
                    total += sizes[end - 1]
                    if total > limit, end - start > 1 {
                        break
                    }
                    let cost = before.cost + total * total
                    if cost < next[end]?.cost ?? .max {
                        next[end] = (cost, before.cuts + [start ..< end])
                    }
                }
            }
            best = next
        }
        return best[sizes.count]?.cuts.map(Array.init) ?? []
    }
}
