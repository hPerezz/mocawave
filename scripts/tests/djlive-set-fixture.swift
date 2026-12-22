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
        let store = DJLiveSetStore(defaults: defaults)
        var draft = DJLiveSet(name: "Set", sources: [URL(fileURLWithPath: "/fixture", isDirectory: true)],
                              orders: [[one, two, three], [two, three, one], [three, one, two]],
                              selected: 1, minutes: 60, anchor: two, offset: "00:42", at: 30)
        try store.save(draft)
        let restored = DJLiveSetStore(defaults: defaults)
        precondition(restored.sets == [draft])
        draft.orders[1].swapAt(0, 1)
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
