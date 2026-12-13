import Foundation

/// A one-frame preview, never an edit to the recorded stroke. Training data,
/// attribution and holdout metrics are in ios/ci/trajectory/README.md.
enum TrajectoryModel {
    static func predict(_ raw: [InkSample], zoom: CGFloat, frameDuration: TimeInterval) -> InkSample? {
        guard raw.count >= 5, let tip = raw.last, zoom.isFinite, zoom > 0,
              frameDuration.isFinite, frameDuration >= 0.004,
              tip.force.isFinite, tip.azimuth.isFinite, tip.altitude.isFinite, tip.roll.isFinite else { return nil }
        let horizon = min(frameDuration, 1.0 / 60.0)
        let scale = Double(zoom)
        let end = raw.count - 1
        var features = SIMD8<Double>(repeating: 0)
        var ux = 0.0, uy = 0.0, speed = 0.0
        var elapsed = 0.0, firstInterval = 0.0

        // Express the previous three velocities in the latest tangent/normal
        // frame. Segment midpoint times account for nonuniform Pencil sampling.
        for i in 0..<4 {
            let p = raw[end - i]
            let older = raw[end - i - 1]
            let dt = p.time - older.time
            guard dt >= 0.0025, dt <= 0.020 else { return nil }
            let vx = Double(p.point.x - older.point.x) / dt
            let vy = Double(p.point.y - older.point.y) / dt
            let magnitude = hypot(vx, vy)
            guard magnitude.isFinite, magnitude > 0 else { return nil }
            if i == 0 {
                speed = magnitude
                guard speed * scale >= 20, speed * dt * scale >= 0.1 else { return nil }
                ux = vx / speed
                uy = vy / speed
                firstInterval = dt
            } else {
                let ratio = magnitude / speed
                let parallel = (vx * ux + vy * uy) / speed
                let cosine = parallel / ratio
                // Suppress reversals, corners and sharp changes of speed.
                guard ratio >= 0.33, ratio <= 3, cosine >= 0.45 else { return nil }
                if i == 1 && (ratio < 0.6 || ratio > 1.7 || cosine < 0.80) { return nil }
                let lateral = (vy * ux - vx * uy) / speed
                let gain = (horizon + firstInterval) / (2 * elapsed + dt - firstInterval)
                features[2 * i - 2] = (1 - parallel) * gain
                features[2 * i - 1] = -lateral * gain
            }
            elapsed += dt
        }

        // Bias-free 6 → 12 → 2 residual MLP. Identity for constant velocity.
        // Accumulate the output directly to avoid heap buffers in the hot path.
        var forward = 0.0, sideways = 0.0
        for unit in 0..<12 {
            var value = 0.0
            for channel in 0..<6 {
                value += features[channel] * hiddenWeights[unit * 6 + channel]
            }
            let response = tanh(value)
            forward += response * outputWeights[unit]
            sideways += response * outputWeights[12 + unit]
        }
        guard forward.isFinite, sideways.isFinite else { return nil }
        let x = 1 + max(-0.4, min(0.12, forward))
        let y = max(-0.32, min(0.32, sideways))
        let distance = speed * horizon
        let limit = min(distance, 12 / scale)
        let step = min(distance, limit / hypot(x, y))
        let dx = (x * ux - y * uy) * step
        let dy = (x * uy + y * ux) * step
        let point = CGPoint(x: tip.point.x + CGFloat(dx), y: tip.point.y + CGFloat(dy))
        let time = tip.time + horizon
        guard point.x.isFinite, point.y.isFinite, time.isFinite, time > tip.time else { return nil }
        return InkSample(point: point, time: time, force: tip.force, altitude: tip.altitude,
                         azimuth: tip.azimuth, roll: tip.roll)
    }

    // Generated weights from ios/ci/trajectory/train.py.
    private static let hiddenWeights: [Double] = [
        -0.35380590924918004, -0.090689815401790538, -0.41070589362819337, 0.23869407461474715, 1.0301194453687965, -0.10518263805337252,
        0.49090042661278066, -0.42688696282425809, 0.016089540734744272, -0.27274390392977416, -0.49377532303534538, 1.1161388106982624,
        -0.55769215422032037, 0.42685992208922546, 0.78986086087531104, -0.52066743210515087, 0.045935903085562134, 0.49471993686171373,
        -0.80313627052274794, -0.048524655284096899, -1.220997453643895, 0.31398053987962832, -0.53793488359177888, 0.15953018460167462,
        0.42169584997084392, -0.81859227695731929, -1.9812321619769244, 0.31871540647013918, 0.7883192907198322, 0.42717651647158206,
        -0.20433983966982222, 0.29927675749276417, -0.4215580869684436, -0.36550646945472248, 0.94619294091282358, -0.038085105321199804,
        -0.37374134581664664, 2.0208137847019549, -1.0276695831165021, -0.80506666777408231, 1.1280201717338829, -0.80197235771915831,
        2.0376982358196321, 1.8961471467809823, -0.24088152029019858, -1.0872560699614389, -1.392212317931627, -0.66295038311273191,
        -0.72055160347624858, -1.2468551284629987, 0.3922821639386066, 1.29932905556655, 0.6058316128353366, 0.65214363559482613,
        -0.16777583812406813, 1.1322077338068368, 0.47641421828353436, -0.45605512077422244, 0.11535500345937517, -1.3176040270617853,
        -0.27900244508686461, 0.8646549128844917, -0.66626255972470816, 0.031218557267590864, 0.16149867389309211, -1.1284757061867068,
        0.65473804068301478, 0.4309395886582375, -0.16560558455563373, -0.16151959624199008, -0.60410769543728815, -0.3084736955679156,
    ]
    private static let outputWeights: [Double] = [
        0.75110693623945035, -0.092466492182626051, -0.011615643489959436, 0.32274974665468364, -0.52928944369569952, 0.85978634187524561,
        -0.65851441970446678, 0.63993817248724782, 0.20197716451658737, 0.11631882780790119, -0.14357927958703706, -0.55605222868110193,
        -0.1761713679395091, 0.20636313042777618, 0.12392415573124363, 0.0025906855494138058, -0.049905427685175155, -0.053908992349282078,
        0.33740922280083441, 0.14402128757003826, 0.5182559621705356, -0.48604629530702143, -0.12951992629097961, 0.025792351677686034,
    ]
}
