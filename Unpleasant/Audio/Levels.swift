import Accelerate

/// One monitor block's levels, measured with vDSP.
struct BlockLevels {
    /// Samples scaled to -1...1.
    let samples: [Float]
    let minimum: Float
    let maximum: Float
    /// dBFS of the block's RMS. A quiet room reads about -78 at +18 dB gain; an unplugged mic about -94.
    let rmsDB: Float
    /// dBFS of the block's largest sample.
    let peakDB: Float

    init(_ pcm: [Int16]) {
        var s = vDSP.integerToFloatingPoint(pcm, floatingPointType: Float.self)
        vDSP.multiply(1.0 / 32768, s, result: &s)
        samples = s
        minimum = vDSP.minimum(s)
        maximum = vDSP.maximum(s)
        rmsDB = Self.dB(vDSP.rootMeanSquare(s))
        peakDB = Self.dB(vDSP.maximumMagnitude(s))
    }

    static func dB(_ x: Float) -> Float { 20 * log10(max(x, 1e-6)) }
}
