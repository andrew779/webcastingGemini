/// The position shown while the user drags the playback slider.
struct Scrubber {
    private(set) var preview: Double?
    private var released: Double?

    mutating func move(to value: Double) {
        // Since iOS 26, Slider writes the released value once more after its
        // end event and never ends that edit, which would freeze the time.
        if value == released { return }
        released = nil
        preview = value
    }

    /// Ends the drag and returns the position to seek to.
    mutating func finish() -> Double? {
        guard let target = preview else { return nil }
        cancel()
        released = target
        return target
    }

    mutating func cancel() {
        preview = nil
        released = nil
    }
}
