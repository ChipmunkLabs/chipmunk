import CoreGraphics
import Foundation

/// Original 40×40 Desktop Chip renderer retained as the Pixel appearance.
/// The palette and all twelve status drawings are the previous desktop art.
struct DesktopChipPixel {
    static let side = 40
    let image: CGImage?
    let alpha: [UInt8]

    init(_ pose: PetStatus, frame: Int) {
        var art = Grid()
        art.draw(pose, frame: frame)
        alpha = art.cells.map { UInt8($0 & 0xff) }
        var rgba = art.cells.map(\.bigEndian)
        let bytes = rgba.withUnsafeMutableBytes { Data($0) }
        let bitmap = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        image = CGDataProvider(data: bytes as CFData).flatMap { data in
            CGImage(width: Self.side, height: Self.side, bitsPerComponent: 8, bitsPerPixel: 32,
                    bytesPerRow: Self.side * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: bitmap,
                    provider: data, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        }
    }

    private struct Grid {
        var cells = [UInt32](repeating: 0, count: side * side)
        let ink: UInt32 = 0x48282aff, cocoa: UInt32 = 0x87442eff, copper: UInt32 = 0xce6d36ff
        let honey: UInt32 = 0xf6a34dff, light: UInt32 = 0xffc974ff, cream: UInt32 = 0xffe1a5ff
        let milk: UInt32 = 0xfff3d6ff, white: UInt32 = 0xffffffff, rose: UInt32 = 0xff9879ff
        let mint: UInt32 = 0x63c08eff, teal: UInt32 = 0x205a57ff, blue: UInt32 = 0x5682ceff
        let red: UInt32 = 0xe94c4cff

        mutating func p(_ x: Int, _ y: Int, _ color: UInt32) {
            if x >= 0 && x < side && y >= 0 && y < side { cells[y * side + x] = color }
        }
        mutating func box(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ color: UInt32) {
            for j in y..<(y+h) { for i in x..<(x+w) { p(i, j, color) } }
        }
        mutating func oval(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ color: UInt32) {
            for j in 0..<h {
                for i in 0..<w {
                    let a = (2*i + 1 - w)*h, b = (2*j + 1 - h)*w
                    if a*a + b*b <= w*w*h*h { p(i+x, j+y, color) }
                }
            }
        }
        mutating func sparkle(_ x: Int, _ y: Int) {
            box(x-2, y, 5, 1, light)
            box(x, y-2, 1, 5, light)
            p(x, y, white)
        }
        mutating func acorn(_ x: Int, _ y: Int) {
            oval(x+1, y+2, 8, 8, ink)
            oval(x+2, y+2, 6, 7, honey)
            box(x+3, y+5, 1, 2, milk)
            oval(x, y+1, 10, 5, ink)
            oval(x+1, y+2, 8, 3, cocoa)
            box(x+4, y, 2, 2, ink)
            box(x+6, y-1, 3, 2, teal)
            box(x+6, y-1, 2, 1, mint)
        }
        mutating func draw(_ pose: PetStatus, frame: Int) {
            let t = ((frame % 8) + 8) % 8
            let up = [0,0,1,1,1,1,0,0][t]
            let bounce = [0,1,2,3,3,2,1,0][t]
            let rest = pose == .resting
            let y = rest ? 8 - up : (pose == .complete ? -bounce : -up)
            let x = pose == .error ? -1 : 0
            oval(21, 13-up, 17, 24, ink)
            oval(21, 14-up, 16, 21, cocoa)
            oval(23, 14-up, 13, 18, honey)
            oval(23, 15-up, 11, 17, copper)
            oval(24, 16-up, 8, 13, ink)
            oval(23, 17-up, 7, 11, cream)
            oval(22, 20-up, 6, 8, cocoa)
            oval(9, 18, 21, 19, ink)
            oval(10, 19, 19, 17, copper)
            oval(12, 20, 16, 15, honey)
            oval(12, 22, 13, 14, cream)
            oval(12, 24, 11, 11, milk)
            for start in [8,20] {
                oval(start, 33, 9, 5, ink)
                oval(start+1, 34, 7, 3, honey)
                box(start+2, 34, 4, 1, light)
            }
            for ear in [4,20] {
                let height = pose == .listening ? 12 : 10
                let top = 15 - height + y
                oval(ear+x, top, 9, height, ink)
                oval(ear+x+1, top+1, 7, height-2, honey)
                oval(ear+x+2, top+3, 5, height-5, cocoa)
                oval(ear+x+3, top+4, 3, height-6, rose)
            }
            oval(3+x, 7+y, 26, 21, ink)
            oval(4+x, 8+y, 24, 19, honey)
            oval(6+x, 9+y, 19, 16, light)
            for (start, delta) in [(10,1), (19,-1)] {
                for n in 0..<6 {
                    let stripe = start + (n/3)*delta + x
                    box(stripe, 9+n+y, n < 4 ? 3 : 2, 1, cocoa)
                    p(stripe+1, 9+n+y, ink)
                }
            }
            box(15+x, 8+y, 2, 6, cream)
            for left in [2,15] {
                oval(left+x, 16+y, 15, 12, ink)
                oval(left+1+x, 16+y, 13, 11, cream)
                oval(left+2+x, 17+y, 12, 9, milk)
            }
            oval(9+x, 16+y, 14, 12, ink)
            oval(8+x, 15+y, 16, 12, cream)
            oval(9+x, 16+y, 14, 10, milk)
            for eye in [9,20] {
                if rest || (pose == .idle && t == 7) || pose == .complete {
                    box(eye, 18+y, 3, 1, ink)
                    if pose == .complete { p(eye+1, 17+y, ink) }
                } else {
                    oval(eye+x, 14+y, 4, 6, ink)
                    box(eye+x+1, 15+y, 2, 2, white)
                    p(eye+x+2, 18+y, cocoa)
                }
            }
            box(6+x, 21+y, 4, 2, rose)
            box(22+x, 21+y, 4, 2, rose)
            oval(14+x, 19+y, 4, 3, ink)
            box(15+x, 19+y, 2, 1, cocoa)
            if pose == .listening || pose == .error {
                oval(15+x, 22+y, 2, 2+up, ink)
            } else {
                box(15+x, 21+y, 2, 2, ink)
                box(13+x, 23+y, 2, 1, ink)
                box(17+x, 23+y, 2, 1, ink)
            }
            for paw in [10,20] {
                oval(paw, 26-up, 6, 6, ink)
                oval(paw+1, 27-up, 4, 4, honey)
                box(paw+2, 27-up, 2, 1, light)
            }
            switch pose {
            case .idle: acorn(13, 26-up)
            case .resting:
                oval(5, 32, 27, 6, ink); oval(6, 32, 25, 5, honey); oval(8, 33, 21, 3, copper)
                for n in 0..<3 {
                    let top = 9 - n*3 - up
                    box(21+n*3, top, 4, 1, blue); box(21+n*3, top+3, 4, 1, blue)
                    p(23+n*3, top+1, blue); p(22+n*3, top+2, blue)
                }
            case .listening:
                for i in 0..<3 {
                    let height = (i == 1 ? 4 : 2) + (i == 1 ? bounce : 3-bounce)
                    box(30+i*3, 8-height/2, 2, height, teal)
                    box(30+i*3, 8-height/2, 1, height, mint)
                }
            case .thinking: acorn(28, 5-bounce)
            case .writing:
                box(13, 26, 13, 10, ink); box(14, 27, 11, 8, milk)
                for n in 0..<3 { box(15, 28+n*2, 5+n, 1, cocoa) }
                for n in 0..<9 {
                    box(18+n+bounce, 30-n, 4, 3, ink)
                    box(19+n+bounce, 30-n, 2, 2, n > 6 ? rose : honey)
                }
            case .checking:
                for n in 0..<6 { box(26+n, 21+n+up, 4, 3, ink) }
                oval(16, 11+up, 15, 15, ink); oval(17, 12+up, 13, 13, teal)
                oval(18, 13+up, 11, 11, 0xb7e8e8ff)
                oval(20+up, 14+up, 6, 9, ink); box(21+up, 15+up, 3, 3, white)
                p(26, 16+up, white)
            case .delegating: acorn(8, 26-up); acorn(18, 25+up)
            case .waiting:
                box(25, 3-up, 12, 14, ink); box(26, 4-up, 10, 12, cream)
                box(29, 6-up, 5, 2, cocoa); box(28, 7-up, 2, 2, cocoa); box(33, 7-up, 2, 3, cocoa)
                box(30, 9-up, 4, 2, cocoa); box(30, 10-up, 2, 2, cocoa); box(30, 13-up, 2, 2, cocoa)
            case .paused:
                oval(22, 20, 16, 16, ink); oval(23, 21, 14, 14, blue)
                box(26, 24, 3, 8, white); box(31, 24, 3, 8, white)
            case .error:
                oval(23, 3-up, 15, 15, ink); oval(24, 4-up, 13, 13, red)
                box(29, 6-up, 3, 6, white); box(29, 13-up, 3, 2, white)
            case .complete:
                acorn(13, 26-bounce); sparkle(33, 7+up); sparkle(4, 5+up)
            case .disconnected:
                oval(23, 3, 15, 15, ink); oval(24, 4, 13, 13, milk)
                for n in 0..<7 { box(27+n, 7+n, 2, 2, cocoa); box(27+n, 13-n, 2, 2, cocoa) }
            }
            let original = cells
            for y in 1..<(side-1) {
                for x in 1..<(side-1) where original[y * side + x] != 0 {
                    for (a,b) in [(-1,0),(1,0),(0,1),(0,-1)] where original[(y+b)*side+x+a] == 0 {
                        p(x+a, y+b, white)
                    }
                }
            }
        }
    }
}
