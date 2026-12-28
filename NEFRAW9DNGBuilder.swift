import Foundation

enum NEFRAW9DNGBuilder {
    static func makeDNG(nef: PCNEFData) -> Data {
        var d = Data()
        func u16(_ v: UInt16) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 2)) }
        func u32(_ v: UInt32) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 4)) }

        d.append(contentsOf: [0x49, 0x49]); u16(42); u32(8)
        let count: UInt16 = 27
        var extra = Data()
        let extraBase = UInt32(8 + 2 + Int(count) * 12 + 4)
        var tags: [(UInt16, UInt16, UInt32, UInt32)] = []

        func inl(_ t: UInt16, _ ty: UInt16, _ c: UInt32, _ v: UInt32) { tags.append((t, ty, c, v)) }
        func ext(_ t: UInt16, _ ty: UInt16, _ c: UInt32, _ b: Data) {
            let off = extraBase + UInt32(extra.count)
            extra.append(b)
            if extra.count % 2 != 0 { extra.append(0) }
            tags.append((t, ty, c, off))
        }
        func packSRat(_ arr: [Double]) -> Data {
            var out = Data()
            for v in arr {
                var n = Int32((v * 10000.0).rounded()).littleEndian
                var den = Int32(10000).littleEndian
                out.append(Data(bytes: &n, count: 4)); out.append(Data(bytes: &den, count: 4))
            }
            return out
        }

        let byteCount = UInt32(nef.width * nef.height * 2)
        inl(254, 4, 1, 0); inl(256, 4, 1, UInt32(nef.width)); inl(257, 4, 1, UInt32(nef.height))
        inl(258, 3, 1, 16); inl(259, 3, 1, 1); inl(262, 3, 1, 32803)
        let stripIdx = tags.count
        inl(273, 4, 1, 0); inl(274, 3, 1, 1); inl(277, 3, 1, 1)
        inl(278, 4, 1, UInt32(nef.height)); inl(279, 4, 1, byteCount); inl(284, 3, 1, 1)
        inl(33421, 3, 2, 0x00020002); inl(33422, 1, 4, 0x02010100)
        inl(50706, 1, 4, 0x00000401); inl(50707, 1, 4, 0x00000101)
        inl(50714, 4, 1, nef.black); inl(50717, 4, 1, nef.white)

        let cmStdA = [0.9718, -0.3512, -0.0911, -0.3958, 1.1843, 0.2371, -0.0419, 0.1292, 0.6725]
        ext(50721, 10, 9, packSRat(cmStdA))

        var cmD65: [Double] = []
        withUnsafeBytes(of: nef.cm) { ptr in
            cmD65 = Array(ptr.bindMemory(to: Double.self))
        }
        ext(50722, 10, 9, packSRat(cmD65))

        var wb = Data()
        withUnsafeBytes(of: nef.wb) { ptr in
            for v in ptr.bindMemory(to: Double.self) {
                var n = UInt32((v * 10000).rounded()).littleEndian; var den = UInt32(10000).littleEndian
                wb.append(Data(bytes: &n, count: 4)); wb.append(Data(bytes: &den, count: 4))
            }
        }
        ext(50728, 5, 3, wb)
        ext(50730, 10, 1, packSRat([-0.45]))

        inl(50778, 3, 1, 17)
        inl(50779, 3, 1, 21)

        let fmStdA = [0.7192, 0.2145, 0.0306, 0.2801, 0.7289, -0.0090, 0.0125, -0.0984, 0.9111]
        let fmD65  = [0.6941, 0.2389, 0.0313, 0.2598, 0.7512, -0.0110, 0.0142, -0.1105, 0.9215]
        ext(50964, 10, 9, packSRat(fmStdA))
        ext(50965, 10, 9, packSRat(fmD65))

        let gain = max(1.0, nef.iso / 100.0)
        let shot = 1.6e-5 * gain, read = 2.5e-9 * gain * gain
        let npVals = [shot, read, shot * 0.85, read * 0.85, shot * 1.15, read * 1.15]
        var np = Data()
        for v in npVals { var b = v.bitPattern.littleEndian; np.append(Data(bytes: &b, count: 8)) }
        ext(51041, 12, 6, np)

        tags[stripIdx].3 = extraBase + UInt32(extra.count)
        u16(count)
        for t in tags { u16(t.0); u16(t.1); u32(t.2); u32(t.3) }
        u32(0)
        d.append(extra)
        if let px = nef.pixels {
            d.append(Data(bytes: px, count: Int(byteCount)))
        }
        return d
    }
}
