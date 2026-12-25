import Foundation

@main
struct Fixture {
    @MainActor
    static func main() throws {
        let suite = "DJLiveSetFixture.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let one = URL(fileURLWithPath: "/fixture/One.wav")
        let two = URL(fileURLWithPath: "/fixture/Two.wav")
        let three = URL(fileURLWithPath: "/fixture/Three.wav")
        let unrelated = URL(fileURLWithPath: "/fixture/Unrelated.wav")
        let progress = DJSetScanProgress(urls: [one, two, two, three],
                                         durations: [one: 60, three: .nan],
                                         pending: [two, unrelated])
        precondition(progress.ready == [one] && progress.queued == [two] && progress.missing == [three])
        precondition(progress.total == 3 && !progress.complete)
        let finished = DJSetScanProgress(urls: [one], durations: [one: 60], pending: [unrelated])
        precondition(finished.complete)
        let store = DJLiveSetStore(defaults: defaults)
        var draft = DJLiveSet(name: "Set", sources: [URL(fileURLWithPath: "/fixture", isDirectory: true)],
                              orders: [[one, two, three], [two, three, one], [three, one, two]],
                              selected: 1, minutes: 60, anchor: two, offset: "00:42", at: 30)
        try store.save(draft)
        let restored = DJLiveSetStore(defaults: defaults)
        precondition(restored.sets == [draft])
        let original = draft.orders
        draft.orders[1] = DJSetReorder.moving(two, to: one, edge: .after,
                                             in: original[1], displayed: [two, one])!
        precondition(draft.orders[1] == [three, one, two])
        precondition(draft.orders[0] == original[0] && draft.orders[2] == original[2])
        precondition(DJSetReorder.moving(three, to: one, edge: .before,
                                         in: original[0], displayed: original[0]) == [three, one, two])
        precondition(DJSetReorder.moving(one, to: three, edge: .after,
                                         in: original[0], displayed: original[0]) == [two, three, one])
        precondition(DJSetReorder.moving(one, to: two, edge: .before,
                                         in: original[0], displayed: original[0]) == nil)
        precondition(DJSetReorder.moving(one, to: one, edge: .after,
                                         in: original[0], displayed: original[0]) == nil)
        precondition(DJSetReorder.moving(one, to: three, edge: .after,
                                         in: original[0], displayed: [one, two]) == nil)
        draft.name = "Set edited"
        try restored.save(draft)
        let reopened = DJLiveSetStore(defaults: defaults)
        precondition(reopened.sets == [draft])
        var invalid = draft
        invalid.selected = 3
        do {
            try reopened.save(invalid)
            preconditionFailure("Invalid draft accepted")
        } catch DJLiveSetStore.SaveError.invalidDraft {}
        precondition(reopened.sets == [draft])

        var second = draft
        second.id = UUID()
        second.name = "Second set"
        try reopened.save(second)
        let last = DJLiveSetStore(defaults: defaults)
        precondition(last.sets == [draft, second])
        print("Local live set draft fixture passed")
    }
}
