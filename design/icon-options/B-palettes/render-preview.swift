import AppKit
let root = URL(fileURLWithPath: CommandLine.arguments[1])
let entries = try JSONSerialization.jsonObject(with: Data(contentsOf:root.appendingPathComponent("design/icon-options/B-palettes/palettes.json"))) as! [[String:Any]]
let width=1220, height=980
let bitmap=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:width,pixelsHigh:height,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:width*4,bitsPerPixel:32)!
NSGraphicsContext.saveGraphicsState();NSGraphicsContext.current=NSGraphicsContext(bitmapImageRep:bitmap)
NSColor(calibratedRed:0.952,green:0.952,blue:0.937,alpha:1).setFill();NSRect(x:0,y:0,width:width,height:height).fill()
func text(_ value:String,_ x:CGFloat,_ y:CGFloat,_ size:CGFloat,_ color:NSColor,_ weight:NSFont.Weight = .regular){(value as NSString).draw(at:NSPoint(x:x,y:y),withAttributes:[.font:NSFont.systemFont(ofSize:size,weight:weight),.foregroundColor:color])}
text("Interlude / B palettes",48,923,25,NSColor(calibratedWhite:0.18,alpha:1),.medium)
text("同一造型 · 六套配色",49,895,14,NSColor(calibratedWhite:0.5,alpha:1))
for (index, entry) in entries.enumerated() {
 let file=entry["file"] as! String
 let name=String(file.dropLast(4))
 let image=NSImage(contentsOf:root.appendingPathComponent("build/\(name).iconset/icon_512x512@2x.png"))!
 let x=CGFloat(index%3*400+76), y:CGFloat=index<3 ? 610:175
 image.draw(in:NSRect(x:x,y:y,width:240,height:240),from:.zero,operation:.sourceOver,fraction:1)
 let label="B\(index+1) · \(entry["label"] as! String)"
 let labelWidth=(label as NSString).size(withAttributes:[.font:NSFont.systemFont(ofSize:20,weight:.medium)]).width
 text(label,x+120-labelWidth/2,y-44,20,NSColor(calibratedWhite:0.25,alpha:1),.medium)
 for (size,offset) in [(64,48),(32,140),(16,202)] {
  image.draw(in:NSRect(x:x+CGFloat(offset),y:y-110-CGFloat(size/2),width:CGFloat(size),height:CGFloat(size)),from:.zero,operation:.sourceOver,fraction:1)
 }
}
NSGraphicsContext.restoreGraphicsState()
try bitmap.representation(using:.png,properties:[:])!.write(to:root.appendingPathComponent("design/icon-options/B-palettes/preview.png"))
