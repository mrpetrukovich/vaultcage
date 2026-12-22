import Foundation
import CoreGraphics
import ImageIO

// Vector master for the Finder icon. The status menu uses template SF Symbols.
func render(_ side: Int, _ url: URL) {
    let rgb = CGColorSpaceCreateDeviceRGB()
    let g = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side*4,
                      space: rgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    g.scaleBy(x: CGFloat(side)/1024, y: CGFloat(side)/1024)
    func color(_ n: Int, _ a: CGFloat = 1) -> CGColor {
        CGColor(red: CGFloat(n>>16)/255, green: CGFloat((n>>8)&255)/255, blue: CGFloat(n&255)/255, alpha: a)
    }
    func box(_ margin: CGFloat, _ radius: CGFloat) -> CGPath {
        CGPath(roundedRect: CGRect(x:margin,y:margin,width:1024-margin*2,height:1024-margin*2),
               cornerWidth:radius,cornerHeight:radius,transform:nil)
    }
    func fill(_ shape: CGPath, _ color: CGColor) {
        g.setFillColor(color)
        g.addPath(shape)
        g.fillPath()
    }
    func gradient(_ shape: CGPath, _ a: Int, _ b: Int) {
        g.saveGState()
        g.addPath(shape)
        g.clip()
        let ramp = CGGradient(colorsSpace:rgb, colors:[color(a),color(b)] as CFArray, locations:nil)!
        g.drawLinearGradient(ramp,start:CGPoint(x:300,y:915),end:CGPoint(x:700,y:100),options:[.drawsBeforeStartLocation,.drawsAfterEndLocation])
        g.restoreGState()
    }
    let body = box(92,190)
    g.saveGState()
    g.setShadow(offset:CGSize(width:0,height:-16),blur:30,color:color(0x05152B,0.36))
    fill(body,color(0x0B2132))
    g.restoreGState()
    gradient(body,0x275674,0x071023)
    gradient(box(107,177),0x1C3B54,0x0C182D)
    func circle(_ r: CGFloat) -> CGPath {
        CGPath(ellipseIn:CGRect(x:512-r,y:512-r,width:2*r,height:2*r),transform:nil)
    }
    fill(circle(313),color(0x071728))
    gradient(circle(294),0x8EFFEF,0x13A7AC)
    gradient(circle(244),0x163951,0x0F2034)
    g.saveGState()
    g.translateBy(x:512,y:512)
    for i in 0..<12 {
        if i%3==0 || side>32 {
            g.setFillColor(color(0x7DEBDC, i%3==0 ? 1:0.6))
            g.fill(CGRect(x:-10,y:i%3==0 ? 170:188,width:20,height:i%3==0 ? 44:26))
        }
        g.rotate(by:.pi/6)
    }
    g.restoreGState()
    g.setFillColor(color(0xEDFFFD))
    g.fillEllipse(in:CGRect(x:426,y:472,width:172,height:172))
    g.move(to:CGPoint(x:480,y:509))
    g.addLine(to:CGPoint(x:451,y:385))
    g.addLine(to:CGPoint(x:573,y:385))
    g.addLine(to:CGPoint(x:544,y:509))
    g.fillPath()
    let dest = CGImageDestinationCreateWithURL(url as CFURL,"public.png" as CFString,1,nil)!
    CGImageDestinationAddImage(dest,g.makeImage()!,nil)
    precondition(CGImageDestinationFinalize(dest))
}
let out = URL(fileURLWithPath:CommandLine.arguments[1])
for size in [16,32,128,256,512] {
    for scale in [1,2] {
        let file = "icon_\(size)x\(size)" + (scale==1 ? "" : "@2x") + ".png"
        render(size*scale, out.appendingPathComponent(file))
    }
}

// PNG-backed ICNS entries, including the Retina sizes.
func chunk(_ code: String, _ bytes: Data) -> Data {
    var payload = Data(code.utf8)
    var length = UInt32(bytes.count + 8).bigEndian
    withUnsafeBytes(of: &length) { payload.append(contentsOf:$0) }
    payload.append(bytes)
    return payload
}
var payload = Data()
for (code,name) in [("icp4","16x16"),("icp5","32x32"),("ic07","128x128"),("ic08","256x256"),("ic09","512x512"),("ic11","16x16@2x"),("ic12","32x32@2x"),("ic13","128x128@2x"),("ic14","256x256@2x"),("ic10","512x512@2x")] {
    let png = try Data(contentsOf: out.appendingPathComponent("icon_\(name).png"))
    payload.append(chunk(code,png))
}
try chunk("icns",payload).write(to:URL(fileURLWithPath:CommandLine.arguments[2]))
