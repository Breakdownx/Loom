struct SpellingSimilarity {
    private static let mostRoots = 80
    private static let mostForms = 6_000
    private static let effort = 3_000_000
    static let longest = 48

    private let rules: SpellingRules
    private let words: SpellingWords
    private let flags: SpellingFlagTable
    private let wanted: [UInt16]

    init(_ dictionary: LoomSpellingDictionary, _ wanted: [UInt16]) { (rules, words, flags, self.wanted) = (dictionary.rules, dictionary.words, dictionary.flags, wanted) }

    func nearest(_ limit: Int, unlike: Set<[UInt16]>) -> [[UInt16]] {
        let reach = min(4, max(1, (wanted.count + 1) / 3))
        var best: [(word: [UInt16], cost: Int)] = [], seen = unlike, left = Self.mostForms, work = Self.effort
        var rows: [Int] = [], lowered: [UInt16] = [], rootWord: [UInt16] = [], form: [UInt16] = []
        func fits(_ length: Int) -> Bool { abs(length - wanted.count) <= reach }
        func offer(_ word: [UInt16]) {
            left -= 1
            let most = best.count < limit ? reach * 5 : min(reach * 5, ((best.last?.cost ?? 0) - 1) / 2)
            guard fits(word.count), let cost = distance(word, within: most, &rows, &lowered) else { return }
            let place = best.firstIndex { $0.cost > cost } ?? best.count
            guard place < limit else { return }
            let owned = Array(word)
            guard seen.insert(owned).inserted else { return }
            best.insert((owned, cost), at: place)
            if best.count > limit { best.removeLast() }
        }
        for root in roots() {
            let start = Int(words.ends[root]), end = Int(words.ends[root + 1])
            rootWord.removeAll(keepingCapacity: true)
            rootWord.reserveCapacity(end - start)
            for at in start ..< end { rootWord.append(words.letters[at]) }
            offer(rootWord)
            for flag in flags.flags(words.flags(root)) {
                for index in rules.suffixes.byFlag[flag] ?? [] {
                    work -= 1
                    guard left > 0, work > 0 else { break }
                    let affix = rules.suffixes.affixes[index]
                    guard fits(rootWord.count - affix.strip.count + affix.add.count),
                          rules.suffixes.appendAdded(index, atEndOf: rootWord, into: &form) else { continue }
                    offer(form)
                }
                for index in rules.prefixes.byFlag[flag] ?? [] {
                    work -= 1
                    guard left > 0, work > 0 else { break }
                    let affix = rules.prefixes.affixes[index]
                    guard fits(rootWord.count - affix.strip.count + affix.add.count),
                          rules.prefixes.appendAdded(index, atStartOf: rootWord, into: &form) else { continue }
                    offer(form)
                }
            }
            if left <= 0 || work <= 0 { break }
        }
        return best.map(\.word)
    }

    private func roots() -> [Int] {
        let wantedCount = wanted.count
        guard wantedCount > 0 else { return [] }
        var unique: [UInt16] = []
        unique.reserveCapacity(wantedCount)
        var slotLetter = [UInt16](repeating: 0, count: 64)
        var slotPlace = [UInt16](repeating: 0, count: 64)
        var follows = [UInt64](repeating: 0, count: wantedCount + 1)
        var goal: [Int] = []
        goal.reserveCapacity(wantedCount)
        var mask: UInt64 = 0, wantedBigrams: UInt64 = 0
        for i in 0 ..< wantedCount {
            let letter = wanted[i]
            let bit = Int(letter & 63)
            mask |= 1 &<< UInt64(bit)
            if i > 0 { wantedBigrams |= SpellingWords.bigramBit(wanted[i - 1], letter) }
            let place: Int
            if slotPlace[bit] != 0, slotLetter[bit] == letter {
                place = Int(slotPlace[bit])
            } else if let found = unique.firstIndex(of: letter) {
                place = found + 1
            } else {
                unique.append(letter)
                place = unique.count
                if slotPlace[bit] == 0 {
                    slotLetter[bit] = letter
                    slotPlace[bit] = UInt16(place)
                }
            }
            goal.append(place)
        }
        for i in 0 ..< max(0, goal.count - 1) { follows[goal[i]] |= 1 << UInt64(goal[i + 1]) }
        let fastShift = unique.count < 64
        @inline(__always)
        func slowPlaceOf(_ raw: UInt16) -> Int {
            let letter = rules.letters.lower(raw)
            let bit = Int(letter & 63)
            guard mask & (1 &<< UInt64(bit)) != 0 else { return 0 }
            if slotLetter[bit] == letter { return Int(slotPlace[bit]) }
            for i in 0 ..< unique.count where unique[i] == letter { return i + 1 }
            return 0
        }
        let pageBase = wanted[0] & 0xFF80
        var pagePlace = [UInt16](repeating: 0, count: 128)
        for offset in 0 ..< 128 { pagePlace[offset] = UInt16(slowPlaceOf(pageBase &+ UInt16(offset))) }
        @inline(__always)
        func placeOf(_ raw: UInt16) -> Int {
            let delta = raw &- pageBase
            return delta < 128 ? Int(pagePlace[Int(delta)]) : slowPlaceOf(raw)
        }
        @inline(__always)
        func neededBigrams(_ need: Int, _ pen: Int) -> Int {
            let target = need + pen
            guard target > 4 else { return 0 }
            let req = (target + 3) / 4
            let b = (req + 2) / 4
            return b < wantedCount ? b : (req - wantedCount + 2) / 3
        }
        let invMask = ~mask, invBigrams = ~wantedBigrams, firstGoal = goal[0]
        let letters = words.letters, ends = words.ends
        let simBuckets = words.simBuckets, simLetters = words.simLetters, simBigrams = words.simBigrams, simWords = words.simWords
        let maxStoredLen = simBuckets.count - 2
        var ranked: [(word: Int, score: Int)] = []
        ranked.reserveCapacity(Self.mostRoots)
        @inline(__always)
        func worse(_ a: (word: Int, score: Int), _ b: (word: Int, score: Int)) -> Bool {
            a.score != b.score ? a.score < b.score : a.word > b.word
        }
        @inline(__always)
        func siftDown(_ start: Int) {
            var parent = start
            let count = ranked.count
            while true {
                let left = parent &* 2 &+ 1
                guard left < count else { break }
                let right = left &+ 1
                let pick = right < count && worse(ranked[right], ranked[left]) ? right : left
                guard worse(ranked[pick], ranked[parent]) else { break }
                ranked.swapAt(parent, pick)
                parent = pick
            }
        }
        var floor = 0, floorWord = Int.max
        let deltas = [0, -1, 1, -2, -3, 2, -4, -5, 3, -6, -7, -8]
        for delta in deltas {
            let length = wantedCount + delta
            guard length >= 1, length <= maxStoredLen else { continue }
            let bucketStart = simBuckets[length], bucketEnd = simBuckets[length + 1]
            guard bucketStart < bucketEnd else { continue }
            let pen = abs(delta) * 2 + max(0, delta) * 2
            var minBigrams = neededBigrams(floor > 0 ? floor : 1, pen)
            let maxPossibleBigrams = length - 1
            guard minBigrams <= maxPossibleBigrams else { continue }
            var maxStrange = minBigrams == 0 ? 2 : min(2, maxPossibleBigrams - minBigrams)
            var maxMiss = maxPossibleBigrams - minBigrams
            for pos in bucketStart ..< bucketEnd {
                let diff = simLetters[pos] & invMask
                let once = diff & (diff &- 1)
                if maxStrange == 2 {
                    if once & (once &- 1) != 0 { continue }
                } else if maxStrange == 1 {
                    if once != 0 { continue }
                } else if diff != 0 {
                    continue
                }
                let bm = simBigrams[pos]
                if minBigrams > 0, bm & wantedBigrams == 0 { continue }
                if (bm & invBigrams).nonzeroBitCount > maxMiss { continue }
                let index = Int(simWords[pos])
                let wordStart = Int(ends[index])
                var last = placeOf(letters[wordStart])
                var score = 0
                if last == firstGoal {
                    score = 1
                    var offset = 1
                    let prefixLimit = min(length, wantedCount)
                    while offset < prefixLimit {
                        let place = placeOf(letters[wordStart &+ offset])
                        if (fastShift ? (follows[last] & (1 &<< UInt64(place))) : (follows[last] & (1 << UInt64(place)))) != 0 { score &+= 3 }
                        last = place
                        if place != goal[offset] {
                            offset &+= 1
                            break
                        }
                        score &+= 1
                        offset &+= 1
                    }
                    while offset < length {
                        let place = placeOf(letters[wordStart &+ offset])
                        if (fastShift ? (follows[last] & (1 &<< UInt64(place))) : (follows[last] & (1 << UInt64(place)))) != 0 { score &+= 3 }
                        last = place
                        offset &+= 1
                    }
                } else {
                    for offset in 1 ..< length {
                        let place = placeOf(letters[wordStart &+ offset])
                        if (fastShift ? (follows[last] & (1 &<< UInt64(place))) : (follows[last] & (1 << UInt64(place)))) != 0 { score &+= 3 }
                        last = place
                    }
                }
                score = score &* 4 &- pen
                guard score > floor || (ranked.count == Self.mostRoots && score == floor && index < floorWord) else { continue }
                if ranked.count < Self.mostRoots {
                    ranked.append((index, score))
                    if ranked.count == Self.mostRoots {
                        for i in (0 ..< Self.mostRoots / 2).reversed() { siftDown(i) }
                        floor = ranked[0].score
                        floorWord = ranked[0].word
                        minBigrams = neededBigrams(floor, pen)
                        if minBigrams > maxPossibleBigrams { break }
                        maxStrange = minBigrams == 0 ? 2 : min(2, maxPossibleBigrams - minBigrams)
                        maxMiss = maxPossibleBigrams - minBigrams
                    }
                } else {
                    ranked[0] = (index, score)
                    siftDown(0)
                    let newFloor = ranked[0].score
                    floorWord = ranked[0].word
                    if newFloor != floor {
                        floor = newFloor
                        minBigrams = neededBigrams(floor, pen)
                        if minBigrams > maxPossibleBigrams { break }
                        maxStrange = minBigrams == 0 ? 2 : min(2, maxPossibleBigrams - minBigrams)
                        maxMiss = maxPossibleBigrams - minBigrams
                    }
                }
            }
        }
        ranked.sort { $0.score == $1.score ? $0.word < $1.word : $0.score > $1.score }
        return ranked.map(\.word)
    }

    private func distance(_ raw: [UInt16], within limit: Int, _ rows: inout [Int], _ word: inout [UInt16]) -> Int? {
        word.removeAll(keepingCapacity: true)
        word.reserveCapacity(raw.count)
        for letter in raw { word.append(rules.letters.lower(letter)) }
        let wordCount = word.count, width = wordCount + 1
        if rows.count < width * 3 { rows = Array(repeating: 0, count: width * 3) }
        for j in 0 ..< width { rows[j] = j * 4 }
        var before = width * 2, row = 0, next = width
        for i in 0 ..< wanted.count {
            let letter = wanted[i], prevWanted = i > 0 ? wanted[i - 1] : 0
            var least = (i + 1) * 4
            rows[next] = least
            for j in 0 ..< wordCount {
                let other = word[j]
                var cost = min(rows[row + j] + (letter == other ? 0 : 5), rows[row + j + 1] + 4, rows[next + j] + 4)
                if i > 0, j > 0, letter == word[j - 1], prevWanted == other { cost = min(cost, rows[before + j - 1] + 4) }
                rows[next + j + 1] = cost
                if cost < least { least = cost }
            }
            guard least <= limit + 5 else { return nil }
            let saved = before
            before = row
            row = next
            next = saved
        }
        let cost = rows[row + wordCount]
        guard cost <= limit else { return nil }
        return cost * 2 + (word.first == wanted.first ? 0 : 3)
    }
}
