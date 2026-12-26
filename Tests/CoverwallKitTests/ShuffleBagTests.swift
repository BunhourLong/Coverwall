import Testing
import CoverwallKit

private func pool(_ n: Int) -> [String] { (0..<n).map { "img\($0)" } }

@Test func fillShowsDistinctPoolImagesWhenPoolIsLargeEnough() {
    var bag = ShuffleBag(pool: pool(100), columns: 7, rows: 5, seed: 1)
    let shown = bag.fill()
    #expect(shown.count == 35)
    #expect(Set(shown).count == 35)
    #expect(Set(shown).isSubset(of: pool(100)))
}

@Test func sameSeedSameSequenceDifferentSeedDifferent() {
    var a = ShuffleBag(pool: pool(100), columns: 7, rows: 5, seed: 42)
    var b = ShuffleBag(pool: pool(100), columns: 7, rows: 5, seed: 42)
    var c = ShuffleBag(pool: pool(100), columns: 7, rows: 5, seed: 43)
    let first = a.fill()
    #expect(first == b.fill())
    #expect(first != c.fill())
}

@Test func ticksNeverPutADuplicateOnScreen() {
    var bag = ShuffleBag(pool: pool(40), columns: 7, rows: 5, seed: 7)
    _ = bag.fill()
    for _ in 0..<1000 {
        let swaps = bag.tick(swaps: 3, busy: [])
        #expect(!swaps.isEmpty)
        #expect(Set(bag.visible).count == 35)
    }
}

@Test func everyImageShowsOncePerBagCycle() {
    var bag = ShuffleBag(pool: pool(10), columns: 1, rows: 1, seed: 3)
    var seen = Set(bag.fill())
    for _ in 0..<9 { seen.formUnion(bag.tick(swaps: 1, busy: []).map(\.image)) }
    #expect(seen == Set(pool(10)))
}

private func adjacent(_ a: Int, _ b: Int, columns: Int) -> Bool {
    let (ar, ac, br, bc) = (a / columns, a % columns, b / columns, b % columns)
    return abs(ar - br) + abs(ac - bc) == 1
}

@Test func ticksSkipBusyRecentAndAdjacentTiles() {
    var bag = ShuffleBag(pool: pool(100), columns: 7, rows: 5, seed: 9)
    _ = bag.fill()
    var recent: [Int] = []
    for n in 0..<500 {
        let busy: Set<Int> = [n % 35, (n * 11) % 35]
        let tiles = bag.tick(swaps: 3, busy: busy).map(\.tile)
        #expect(!tiles.isEmpty)
        #expect(tiles.allSatisfy { !busy.contains($0) && !recent.contains($0) })
        for a in tiles { for b in tiles where a < b { #expect(!adjacent(a, b, columns: 7)) } }
        recent = Array((recent + tiles).suffix(7))  // last C positions
    }
}

private func hasIdenticalNeighbours(_ shown: [String], columns: Int) -> Bool {
    shown.indices.contains { a in shown.indices.contains { b in a < b && adjacent(a, b, columns: columns) && shown[a] == shown[b] } }
}

@Test func smallPoolRepeatsImagesButNeverSideBySide() {
    var bag = ShuffleBag(pool: pool(6), columns: 4, rows: 3, seed: 5)
    let shown = bag.fill()
    #expect(shown.count == 12)
    #expect(!hasIdenticalNeighbours(shown, columns: 4))
    for _ in 0..<500 {
        #expect(!bag.tick(swaps: 2, busy: []).isEmpty)
        #expect(!hasIdenticalNeighbours(bag.visible, columns: 4))
    }
}

@Test func singleImageFillsEveryTileAndNeverHangs() {
    var bag = ShuffleBag(pool: pool(1), columns: 4, rows: 3, seed: 5)
    #expect(bag.fill() == Array(repeating: "img0", count: 12))
    #expect(bag.tick(swaps: 2, busy: []).isEmpty)  // nothing different to show
}

@Test func emptyPoolShowsNothing() {
    var bag = ShuffleBag(pool: [], columns: 7, rows: 5, seed: 5)
    #expect(bag.fill().isEmpty)
    #expect(bag.tick(swaps: 1, busy: []).isEmpty)
}

@Test func heroLayoutFillsEveryTileAndNeverSwapsNeighboursInOneTick() {
    let slots = Slot.layout(columns: 7, rows: 5, heroes: 3, seed: 2)
    let neighbours = Slot.neighbours(slots)
    var bag = ShuffleBag(pool: pool(100), slots: slots, seed: 9)
    #expect(bag.fill().count == slots.count)
    for _ in 0..<300 {
        let tiles = bag.tick(swaps: 3, busy: []).map(\.tile)
        #expect(!tiles.isEmpty)
        #expect(Set(bag.visible).count == slots.count)
        for tile in tiles { #expect(neighbours[tile].allSatisfy { !tiles.contains($0) }) }
    }
}

@Test(arguments: [0, 3], [1, 3])
func coversThatExactlyFillTheGridAreExchanged(heroes: Int, swaps: Int) throws {
    let slots = Slot.layout(columns: 7, rows: 5, heroes: heroes, seed: 2)
    let neighbours = Slot.neighbours(slots)
    var bag = ShuffleBag(pool: pool(slots.count), slots: slots, seed: 9)
    _ = bag.fill()
    for n in 0..<300 {
        let before = bag.visible
        let busy: Set<Int> = [n % slots.count, (n * 11) % slots.count]
        let result = bag.tick(swaps: swaps, busy: busy)
        try #require(result.count == swaps + 1)  // whole pairs: 1 → 2 tiles, 3 → 4
        for pair in stride(from: 0, to: result.count, by: 2).map({ (result[$0], result[$0 + 1]) }) {
            #expect(pair.0.image == before[pair.1.tile] && pair.1.image == before[pair.0.tile])
        }
        #expect(result.allSatisfy { bag.visible[$0.tile] == $0.image && !busy.contains($0.tile) })
        #expect(Set(bag.visible).count == slots.count)
        let tiles = result.map(\.tile)
        #expect(tiles.allSatisfy { neighbours[$0].allSatisfy { !tiles.contains($0) } })
    }
}

@Test func everyGridWithAsManyCoversAsTilesKeepsChanging() throws {
    var single = ShuffleBag(pool: pool(1), columns: 1, rows: 1, seed: 4)
    _ = single.fill()
    #expect(single.tick(swaps: 1, busy: []).isEmpty)  // 1x1 has no partner
    for columns in 1...5 {
        for rows in 1...5 where columns * rows > 1 {
            var bag = ShuffleBag(pool: pool(columns * rows), columns: columns, rows: rows, seed: 4)
            _ = bag.fill()
            for tick in 1...1000 {
                let before = bag.visible
                _ = bag.tick(swaps: 1, busy: [])
                try #require(bag.visible != before && Set(bag.visible).count == columns * rows, "\(columns)x\(rows), tick \(tick)")
            }
        }
    }
}

@Test(arguments: [6, 35, 36, 100])
func everyTileGetsItsTurnWithinTwoRounds(covers: Int) {
    for seed in UInt64(0)..<20 {
        var bag = ShuffleBag(pool: pool(covers), columns: 7, rows: 5, seed: seed)
        _ = bag.fill()
        var changed = Array(repeating: 0, count: 35), longest = 0
        for tick in 1...1000 {
            for swap in bag.tick(swaps: 1, busy: []) {
                longest = max(longest, tick - changed[swap.tile])
                changed[swap.tile] = tick
            }
        }
        longest = changed.reduce(longest) { max($0, 1000 - $1) }
        #expect(longest <= 69, "seed \(seed)")  // 2 × 35 tiles − 1
    }
}

@Test func tinyGridsStillChangeAsManyTilesAsAsked() {
    var bag = ShuffleBag(pool: pool(20), columns: 2, rows: 2, seed: 8)
    _ = bag.fill()
    for _ in 0..<200 { #expect(bag.tick(swaps: 2, busy: []).count == 2) }  // the two diagonals, in turn
}

@Test func sameSeedSameExchanges() throws {
    var a = ShuffleBag(pool: pool(35), columns: 7, rows: 5, seed: 42)
    var b = ShuffleBag(pool: pool(35), columns: 7, rows: 5, seed: 42)
    #expect(a.fill() == b.fill())
    for _ in 0..<200 {
        let swaps = a.tick(swaps: 3, busy: [])
        try #require(!swaps.isEmpty)
        #expect(swaps == b.tick(swaps: 3, busy: []))
    }
}
