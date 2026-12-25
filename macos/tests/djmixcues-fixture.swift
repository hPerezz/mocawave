import Foundation

@main
struct Fixture {
    @MainActor
    static func main() {
        func cue(_ kind: CueKind, _ time: Double, _ confidence: Float = 0.9, manual: Bool = false) -> Cue {
            Cue(kind: kind, time: time, confidence: confidence, isManual: manual)
        }
        let grid = BeatGrid(bpm: 120, downbeat: 0)
        func track(_ cues: [Cue], grid: BeatGrid? = nil, duration: Double = 100) -> DJMixCues.Track {
            .init(duration: duration, cues: cues, grid: grid)
        }

        let outro = cue(.outro, 60, 0.1, manual: true)
        let intro = cue(.intro, 0)
        let source = track([cue(.outro, 50), outro], grid: grid)
        let destination = track([intro, cue(.drop, 20)], grid: grid)
        let pair = DJMixCues.suggest(from: source, to: destination)
        precondition(pair?.outCue == outro && pair?.inCue == intro && pair?.bars == 8)
        precondition(DJMixCues.suggest(from: source, to: track([intro], grid: grid))?.bars == 16)
        precondition(DJMixCues.suggest(from: source, to: track([intro, cue(.drop, 8)], grid: grid))?.bars == 4)
        precondition(DJMixCues.suggest(from: source, to: track([intro, cue(.drop, 7.9)], grid: grid))?.bars == nil)
        precondition(DJMixCues.suggest(from: source, to: track([cue(.intro, 0.1), cue(.drop, 8)], grid: grid))?.bars == nil)
        precondition(DJMixCues.suggest(from: track([]), to: destination) == nil)
        precondition(DJMixCues.suggest(from: track([cue(.outro, 60, 0.1)]), to: destination) == nil)
        precondition(DJMixCues.suggest(from: track([cue(.outro, 60, 0.5)]), to: destination) == nil)
        precondition(DJMixCues.suggest(from: source, to: track([cue(.intro, 80)])) == nil)
        precondition(DJMixCues.suggest(from: track([cue(.outro, .nan), cue(.outro, 100)]), to: destination) == nil)
        precondition(DJMixCues.suggest(from: track([outro], duration: .infinity), to: destination) == nil)
        precondition(DJMixCues.suggest(from: track([outro]), to: destination)?.bars == nil)

        let variable = BeatGrid(bpm: 120, downbeat: 60, downbeats: [60, 62, 65, 67, 70])
        precondition(DJMixCues.suggest(from: track([outro], grid: variable), to: destination)?.bars == 4)
        let shortMap = BeatGrid(bpm: 120, downbeat: 60, downbeats: [60, 62, 64])
        precondition(DJMixCues.suggest(from: track([outro], grid: shortMap), to: destination)?.bars == nil)
        let invalid = BeatGrid(bpm: 0, downbeat: .nan)
        precondition(DJMixCues.suggest(from: track([outro], grid: invalid), to: destination)?.bars == nil)
        precondition(DJMixCues.suggest(from: track([cue(.outro, 60.5)], grid: grid), to: destination)?.bars == nil)
        print("DJ mix cues fixture passed")
    }
}
