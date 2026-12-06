import AppKit
let image = NSImage(size:NSSize(width:1024,height:1024))
image.lockFocus()
let background=NSBezierPath(roundedRect:NSRect(x:30,y:30,width:964,height:964),xRadius:220,yRadius:220)
NSGradient(starting:NSColor(calibratedRed:0.08,green:0.15,blue:0.13,alpha:1),ending:NSColor(calibratedRed:0.02,green:0.06,blue:0.08,alpha:1))!.draw(in:background,angle:45)
let heights:[CGFloat]=[100,180,280,400,520,390,260,460,620,440,260,160,80]
for(i,h)in heights.enumerated(){let x=CGFloat(150+i*57);let rect=NSRect(x:x,y:512-h/2,width:28,height:h);NSColor(calibratedRed:0.5+Double(i)*0.025,green:0.91,blue:0.37,alpha:1).setFill();NSBezierPath(roundedRect:rect,xRadius:14,yRadius:14).fill()}
image.unlockFocus()
let rep=NSBitmapImageRep(data:image.tiffRepresentation!)!
try rep.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:CommandLine.arguments[1]))
