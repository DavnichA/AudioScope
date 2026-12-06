import AppKit
import AVFoundation
import Accelerate
import CoreAudio
import AudioToolbox

final class SpectrumView: NSView {
    var samples: [Float] = [] { didSet { needsDisplay = true } }
    var image: NSImage? { didSet { needsDisplay = true } }
    var logarithmic = false { didSet { needsDisplay = true } }
    var sampleRate = 48_000.0 { didSet { needsDisplay = true } }
    var palette = 0
    var floorDB: Float = -100
    var ceilingDB: Float = -20
    var timeRange = 0.0...1.0
    var frequencyRange = 0.0...1.0
    var dragEnd: NSPoint?
    var onRangeChanged: ((ClosedRange<Double>)->Void)?
    var dragStart: NSPoint?
    var overviewDB: [Float] = []
    var overviewKey = ""
    var cachedDB: [Float] = []
    var cachedKey = ""
    var revision = 0
    let renderQueue = DispatchQueue(label: "audioscope.spectrum", qos: .userInitiated)
    override var isFlipped: Bool { true }
    override func mouseDown(with event: NSEvent) { dragStart = convert(event.locationInWindow, from: nil) }
    override func mouseDragged(with event: NSEvent) { dragEnd = convert(event.locationInWindow, from:nil); needsDisplay = true }
    override func mouseUp(with event: NSEvent) {
        guard let start = dragStart else { return }
        let end = convert(event.locationInWindow, from: nil)
        if abs(end.x-start.x) > 12 {
            let t = timeRange
            let a = max(0,min(1,Double(min(start.x,end.x)/bounds.width))), b = max(0,min(1,Double(max(start.x,end.x)/bounds.width)))
            timeRange = (t.lowerBound+a*(t.upperBound-t.lowerBound))...(t.lowerBound+b*(t.upperBound-t.lowerBound))
            frequencyRange = 0...1
            onRangeChanged?(timeRange)
            updateScale()
        }
        dragStart = nil; dragEnd = nil; needsDisplay = true
    }
    override var mouseDownCanMoveWindow: Bool { false }
    override func rightMouseDown(with event: NSEvent) {
        let menu = NSMenu()
        for (title, action) in [("Сбросить увеличение", #selector(resetZoom)), ("Палитра: зелёная / огненная / серая", #selector(nextPalette)), ("Порог: −100 / −80 / −60 dBFS", #selector(nextFloor))] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: ""); item.target = self; menu.addItem(item)
        }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }
    @objc func resetZoom() { timeRange = 0...1; frequencyRange = 0...1; onRangeChanged?(timeRange); updateScale() }
    @objc func nextPalette() { palette = (palette+1)%3; updateScale() }
    @objc func nextFloor() { floorDB = floorDB == -100 ? -80 : floorDB == -80 ? -60 : -100; updateScale() }

    var frequencyTicks: [Double] {
        let nyquist = min(sampleRate / 2, 24_000)
        if logarithmic { return [20, 50, 100, 200, 500, 1_000, 2_000, 5_000, 10_000, 20_000].filter { $0 <= nyquist } }
        let step = 1_000.0
        return stride(from: 0.0, through: nyquist, by: step).map { $0 }
    }
    override func draw(_ dirtyRect: NSRect) {
        NSColor(calibratedRed: 0.055, green: 0.067, blue: 0.055, alpha: 1).setFill(); bounds.fill()
        if let image { image.draw(in: bounds); drawFrequencyGrid(); drawSelection(); return }
        guard samples.count > 0 else {
            let s = "Откройте аудиофайл, чтобы увидеть спектрограмму" as NSString
            s.draw(at: NSPoint(x: 22, y: bounds.midY - 8), withAttributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor(calibratedWhite: 0.48, alpha: 1)])
            return
        }
        if let image { image.draw(in: bounds) }
        drawFrequencyGrid()
    }
    private func drawSelection() {
        guard let a = dragStart, let b = dragEnd else { return }
        let rect = NSRect(x:min(a.x,b.x),y:0,width:abs(a.x-b.x),height:bounds.height)
        NSColor.systemBlue.withAlphaComponent(0.25).setFill(); rect.fill()
        NSColor.systemBlue.setStroke(); NSBezierPath(rect:rect).stroke()
    }
    private func drawFrequencyGrid() {
        let duration = Double(samples.count)/sampleRate
        for i in 0...5 {
            let time = duration*(timeRange.lowerBound+Double(i)/5*(timeRange.upperBound-timeRange.lowerBound))
            let text = String(format: "%02d:%05.2f", Int(time)/60,time.truncatingRemainder(dividingBy:60))
            (text as NSString).draw(at:NSPoint(x:max(65,CGFloat(i)*bounds.width/5-55),y:bounds.height-20),withAttributes:[.font:NSFont.monospacedSystemFont(ofSize:11,weight:.medium),.foregroundColor:NSColor.white])
        }

        let nyquist = min(sampleRate / 2, 24_000.0)
        NSColor(calibratedWhite: 1, alpha: 0.10).setStroke()
        for i in 1..<5 { let y = bounds.height * CGFloat(i) / 5; let p = NSBezierPath(); p.move(to: NSPoint(x: 0, y: y)); p.line(to: NSPoint(x: bounds.width, y: y)); p.stroke() }
        for f in frequencyTicks where nyquist > 20 {
            let base = logarithmic ? log(max(20,f) / 20) / log(nyquist / 20) : f / nyquist
            let ratio = (base-frequencyRange.lowerBound)/(frequencyRange.upperBound-frequencyRange.lowerBound)
            if ratio < 0 || ratio > 1 { continue }
            let y = bounds.height * CGFloat(1 - ratio)
            let path = NSBezierPath(); path.move(to: NSPoint(x: 0, y: y)); path.line(to: NSPoint(x: bounds.width, y: y)); path.lineWidth = 0.6
            NSColor(calibratedWhite: 1, alpha: 0.20).setStroke(); path.stroke()
            let text = f >= 1000 ? String(format: f.truncatingRemainder(dividingBy: 1000) == 0 ? "%.0f kHz" : "%.1f kHz", f / 1000) : "\(Int(f)) Hz"
            (text as NSString).draw(at: NSPoint(x: 7, y: max(2, y - 12)), withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor(calibratedWhite: 0.92, alpha: 0.88)])
        }
    }
    func setSamples(_ value: [Float], sampleRate: Double) {
        self.sampleRate = sampleRate
        samples = value
        image = nil
        cachedDB = []; cachedKey = ""; overviewDB = []; overviewKey = ""
        timeRange = 0...1; frequencyRange = 0...1
        needsDisplay = true
        updateScale()
    }
    func updateScale() {
        revision += 1
        let request = revision
        let values = samples, rate = sampleRate, isLog = logarithmic
        let tr = timeRange, fr = frequencyRange, colors = palette, bottom = floorDB, top = ceilingDB
        guard !values.isEmpty else { needsDisplay = true; return }
        renderQueue.async {
            let current = DispatchQueue.main.sync { self.revision == request }
            guard current else { return }
            let key = "\(values.count)-\(rate)-\(isLog)-\(tr)-\(fr)"
            if tr == 0...1 && self.overviewKey == key {
                self.cachedDB = self.overviewDB; self.cachedKey = key
            }
            if self.cachedKey != key {
                self.cachedDB = Self.renderDB(samples: values, sampleRate: rate, logarithmic: isLog, width: 1400, height: 700, timeRange: tr, frequencyRange: fr)
                self.cachedKey = key
                if tr == 0...1 { self.overviewDB = self.cachedDB; self.overviewKey = key }
            }
            let pixels = Self.colorize(self.cachedDB, palette: colors, floor: bottom, ceiling: top)
            DispatchQueue.main.async {
                guard self.revision == request else { return }
                let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1400, pixelsHigh: 700, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 5600, bitsPerPixel: 32)!
                pixels.withUnsafeBytes { raw in
                    if let base = raw.baseAddress, let dest = rep.bitmapData { memcpy(dest, base, min(raw.count, 700 * 5600)) }
                }
                let rendered = NSImage(size: NSSize(width: 1400, height: 700)); rendered.addRepresentation(rep); self.image = rendered; self.needsDisplay = true
            }
        }
    }
    private func heat(_ x: Float) -> NSColor {
        let stops: [(Float, NSColor)] = [(0, NSColor(calibratedRed: 0.07, green: 0.12, blue: 0.19, alpha: 1)), (0.3, NSColor(calibratedRed: 0.08, green: 0.37, blue: 0.48, alpha: 1)), (0.58, NSColor(calibratedRed: 0.08, green: 0.65, blue: 0.43, alpha: 1)), (0.78, NSColor(calibratedRed: 0.68, green: 0.82, blue: 0.27, alpha: 1)), (1, NSColor(calibratedRed: 1, green: 0.61, blue: 0.29, alpha: 1))]
        for i in 1..<stops.count where x <= stops[i].0 { let a = stops[i-1], b = stops[i], t = CGFloat((x-a.0)/(b.0-a.0)); return NSColor(calibratedRed: a.1.redComponent+(b.1.redComponent-a.1.redComponent)*t, green: a.1.greenComponent+(b.1.greenComponent-a.1.greenComponent)*t, blue: a.1.blueComponent+(b.1.blueComponent-a.1.blueComponent)*t, alpha: 1) }
        return stops.last!.1
    }
    private static func renderDB(samples: [Float], sampleRate: Double, logarithmic: Bool, width: Int, height: Int, timeRange: ClosedRange<Double>, frequencyRange: ClosedRange<Double>) -> [Float] {
        let n = 1024, nyquist = min(sampleRate / 2, 24_000.0)
        var decibels = [Float](repeating: -140, count: width * height)
        let window = (0..<n).map { Float(0.5 - 0.5*cos(2*Double.pi*Double($0)/Double(n-1))) }
        let coherentGain = window.reduce(0,+)
        let fft = vDSP_create_fftsetup(vDSP_Length(log2(Float(n))), FFTRadix(FFT_RADIX2))!
        for x in 0..<width {
            let first = max(0,min(samples.count-1,Int((timeRange.lowerBound+Double(x)/Double(width)*(timeRange.upperBound-timeRange.lowerBound))*Double(samples.count))))
            let last = max(first+1,min(samples.count,Int((timeRange.lowerBound+Double(x+1)/Double(width)*(timeRange.upperBound-timeRange.lowerBound))*Double(samples.count))))
            var maxima = [Float](repeating:0,count:n/2)
            for center in stride(from:first,to:last,by:max(n/2,(last-first)/4)) {
                let start = max(0,min(max(0,samples.count-n),center-n/2))
                var real = [Float](repeating:0,count:n/2), imag = real
                for i in 0..<n/2 {
                    let even = start+2*i, odd = even+1
                    real[i] = even < samples.count ? samples[even]*window[2*i] : 0
                    imag[i] = odd < samples.count ? samples[odd]*window[2*i+1] : 0
                }
                real.withUnsafeMutableBufferPointer { rp in imag.withUnsafeMutableBufferPointer { ip in
                    var split = DSPSplitComplex(realp:rp.baseAddress!,imagp:ip.baseAddress!)
                    vDSP_fft_zrip(fft,&split,1,vDSP_Length(log2(Float(n))),FFTDirection(FFT_FORWARD))
                    for k in 1..<n/2 { maxima[k] = max(maxima[k],hypot(rp[k],ip[k])/coherentGain) }
                }}
            }
                for y in 0..<height {
                    let fraction = frequencyRange.lowerBound + Double(height-y)/Double(height)*(frequencyRange.upperBound-frequencyRange.lowerBound)
                    let frequency = logarithmic ? 20 * pow(max(1.001, nyquist / 20), fraction) : nyquist * fraction
                    let bin = min(n / 2 - 1, max(1, Int(frequency * Double(n) / sampleRate)))
                    let magnitude = maxima[bin]
                    let db = 20 * log10(max(1e-7, magnitude))
                    decibels[y * width + x] = db

                }
        }
        vDSP_destroy_fftsetup(fft)
        return decibels
    }
    private static func colorize(_ values: [Float], palette: Int, floor: Float, ceiling: Float) -> [UInt8] {
        // Lookup table keeps recolouring independent of FFT and avoids a million palette searches.
        let lut: [(UInt8,UInt8,UInt8)] = (0...255).map { index in
            let t = Float(index)/255
            if palette == 2 { return (UInt8(index),UInt8(index),UInt8(index)) }
            if palette == 1 { return (UInt8(min(1,t*3)*255),UInt8(max(0,min(1,t*3-1))*255),UInt8(max(0,t*3-2)*255)) }
            return colorComponents(t)
        }
        var pixels = [UInt8](repeating:255,count:values.count*4)
        for i in values.indices {
            let index = Int(min(255,max(0,(values[i]-floor)/(ceiling-floor)*255)))
            let rgb = lut[index]; pixels[i*4] = rgb.0; pixels[i*4+1] = rgb.1; pixels[i*4+2] = rgb.2
        }
        return pixels
    }
    private static func colorComponents(_ value: Float) -> (UInt8, UInt8, UInt8) {
        let stops: [(Float, (Float, Float, Float))] = [(0, (0.07,0.12,0.19)), (0.3,(0.0,0.22,0.20)), (0.58,(0.0,0.70,0.05)), (0.78,(0.75,0.92,0.0)), (1,(1,0.61,0.29))]
        for i in 1..<stops.count where value <= stops[i].0 {
            let a = stops[i-1], b = stops[i], t = (value-a.0)/(b.0-a.0)
            func channel(_ start: Float, _ end: Float) -> UInt8 { UInt8(max(0, min(255, Int(((start + (end-start)*t) * 255).rounded())))) }
            return (channel(a.1.0, b.1.0), channel(a.1.1, b.1.1), channel(a.1.2, b.1.2))
        }
        return (255,156,74)
    }
}

func spectralCutoff(_ samples: [Float], rate: Double) -> Double? {
    let n = 4096, bins = n/2
    guard samples.count >= n else { return nil }
    var powers = [Double](repeating:0,count:bins)
    let setup = vDSP_create_fftsetup(12,FFTRadix(FFT_RADIX2))!
    defer { vDSP_destroy_fftsetup(setup) }
    for frame in 0..<96 {
        let start = frame*(samples.count-n)/96
        var real = [Float](repeating:0,count:bins), imag = real
        for i in 0..<bins {
            func value(_ k:Int)->Float { samples[start+k]*Float(0.5-0.5*cos(2*Double.pi*Double(k)/Double(n-1))) }
            real[i] = value(2*i); imag[i] = value(2*i+1)
        }
        real.withUnsafeMutableBufferPointer { r in imag.withUnsafeMutableBufferPointer { im in
            var split = DSPSplitComplex(realp:r.baseAddress!,imagp:im.baseAddress!)
            vDSP_fft_zrip(setup,&split,1,12,FFTDirection(FFT_FORWARD))
            for k in 1..<bins { powers[k] += Double(r[k]*r[k]+im[k]*im[k]) }
        }}
    }
    func band(_ hz:Double)->Double {
        let k = Int(hz*Double(n)/rate), span = max(1,Int(250*Double(n)/rate))
        let lo = max(1,k-span), hi = min(bins-1,k+span)
        guard hi > lo else { return 1e-20 }
        return powers[lo...hi].reduce(0,+)/Double(hi-lo+1)+1e-20
    }
    var candidate: Double?, strongest = 18.0
    for hz in stride(from:12000.0,to:min(21000,rate/2-800),by:100) {
        let drop = 10*log10(band(hz-500)/band(hz+500))
        if drop > strongest { strongest = drop; candidate = hz }
    }
    return candidate
}

final class AudioScopeApp: NSObject, NSApplicationDelegate {
    var window: NSWindow!
    var player: AVAudioPlayer?
    var timer: Timer?
    let spectrum = SpectrumView()
    let titleLabel = NSTextField(labelWithString: "Откройте аудиофайл")
    let detailsLabel = NSTextField(labelWithString: "Файл обрабатывается локально на этом Mac")
    let metadata = NSTextView()
    let playButton = NSButton(title: "▶  Воспроизвести", target: nil, action: nil)
    let timeLabel = NSTextField(labelWithString: "00:00 / 00:00")
    let progress = NSSlider(value: 0, minValue: 0, maxValue: 1, target: nil, action: nil)
    var exportButtons: [NSButton] = []
    let vuMeter = VUMeterView()
    let qualityLabel = NSTextField(labelWithString: "—")
    let qualityDetails = NSTextField(labelWithString: "Откройте файл для анализа")
    let timeline = NSSlider(value:0,minValue:0,maxValue:1,target:nil,action:nil)
    let paletteSelect = NSPopUpButton()
    let thresholdSelect = NSPopUpButton()
    let scale = NSSegmentedControl(labels: ["Логарифмическая", "Линейная"], trackingMode: .selectOne, target: nil, action: nil)
    var waveform = WaveformView()
    var openedURL: URL?
    var analysisGeneration = 0

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        buildWindow()
        NSApp.activate(ignoringOtherApps: true)
    }
    func buildWindow() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1240, height: 850), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "AudioScope"; window.center(); window.minSize = NSSize(width: 1060, height: 760)
        window.titlebarAppearsTransparent = true; window.isMovableByWindowBackground = true
        window.backgroundColor = NSColor(calibratedRed: 0.08, green: 0.10, blue: 0.09, alpha: 1)
        if #available(macOS 11.0, *) { window.titlebarSeparatorStyle = .none }
        let root = NSView(); root.wantsLayer = true; root.layer?.backgroundColor = NSColor(calibratedRed: 0.08, green: 0.10, blue: 0.09, alpha: 1).cgColor; window.contentView = root
        let header = NSVisualEffectView(); header.material = .hudWindow; header.blendingMode = .withinWindow; header.state = .active; header.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(header)
        let brand = label("◖  audio", 18, .bold); brand.translatesAutoresizingMaskIntoConstraints = false; header.addSubview(brand)
        let subtitle = label("SCOPE  /  АНАЛИЗ АУДИОФАЙЛОВ", 10, .medium, muted); subtitle.translatesAutoresizingMaskIntoConstraints = false; header.addSubview(subtitle)
        let open = button("＋  Открыть аудиофайл", action: #selector(openFile)); open.translatesAutoresizingMaskIntoConstraints = false; header.addSubview(open)
        let saveSpectrum = button("Сохранить спектр…",action:#selector(exportSpectrum))
        let saveWave = button("Сохранить сигнал…",action:#selector(exportWaveform))
        exportButtons = [saveSpectrum,saveWave]
        for button in exportButtons { button.isHidden = true; (button as? AnimatedButton)?.fillColor = NSColor(calibratedRed:0.48,green:0.77,blue:0.94,alpha:1); button.widthAnchor.constraint(equalToConstant:170).isActive = true; button.heightAnchor.constraint(equalToConstant:40).isActive = true; button.translatesAutoresizingMaskIntoConstraints = false; header.addSubview(button) }
        NSLayoutConstraint.activate([saveSpectrum.trailingAnchor.constraint(equalTo:open.leadingAnchor,constant:-12),saveSpectrum.centerYAnchor.constraint(equalTo:open.centerYAnchor),saveWave.trailingAnchor.constraint(equalTo:saveSpectrum.leadingAnchor,constant:-8),saveWave.centerYAnchor.constraint(equalTo:open.centerYAnchor)])
        let body = NSView(); body.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(body)
        let left = NSStackView(); left.orientation = .vertical; left.alignment = .width; left.distribution = .fill; left.spacing = 12; left.translatesAutoresizingMaskIntoConstraints = false; body.addSubview(left)
        let right = NSStackView(); right.orientation = .vertical; right.alignment = .width; right.distribution = .fill; right.spacing = 12; right.translatesAutoresizingMaskIntoConstraints = false; body.addSubview(right)
        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor), header.trailingAnchor.constraint(equalTo: root.trailingAnchor), header.topAnchor.constraint(equalTo: root.topAnchor), header.heightAnchor.constraint(equalToConstant: 78),
            brand.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 30), brand.topAnchor.constraint(equalTo: header.topAnchor, constant: 16),
            subtitle.leadingAnchor.constraint(equalTo: brand.leadingAnchor), subtitle.topAnchor.constraint(equalTo: brand.bottomAnchor, constant: 1),
            open.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -30), open.centerYAnchor.constraint(equalTo: header.centerYAnchor), open.widthAnchor.constraint(equalToConstant: 220), open.heightAnchor.constraint(equalToConstant: 40),
            body.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 30), body.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -30), body.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 22), body.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -28),
            left.leadingAnchor.constraint(equalTo: body.leadingAnchor), left.topAnchor.constraint(equalTo: body.topAnchor), left.bottomAnchor.constraint(equalTo: body.bottomAnchor),
            right.leadingAnchor.constraint(equalTo: left.trailingAnchor, constant: 20), right.trailingAnchor.constraint(equalTo: body.trailingAnchor), right.topAnchor.constraint(equalTo: body.topAnchor), right.bottomAnchor.constraint(equalTo: body.bottomAnchor),
            left.widthAnchor.constraint(equalTo: right.widthAnchor, multiplier: 2.25)
        ])
        let waveCard = glassCard(); waveCard.heightAnchor.constraint(equalToConstant: 148).isActive = true
        let waveTitle = sectionLabel("ФОРМА СИГНАЛА"); waveTitle.translatesAutoresizingMaskIntoConstraints = false; waveCard.addSubview(waveTitle); waveform.translatesAutoresizingMaskIntoConstraints = false; waveCard.addSubview(waveform)
        NSLayoutConstraint.activate([waveTitle.leadingAnchor.constraint(equalTo: waveCard.leadingAnchor, constant: 16), waveTitle.topAnchor.constraint(equalTo: waveCard.topAnchor, constant: 12), waveTitle.heightAnchor.constraint(equalToConstant: 16), waveform.leadingAnchor.constraint(equalTo: waveCard.leadingAnchor, constant: 12), waveform.trailingAnchor.constraint(equalTo: waveCard.trailingAnchor, constant: -12), waveform.topAnchor.constraint(equalTo: waveTitle.bottomAnchor, constant: 8), waveform.bottomAnchor.constraint(equalTo: waveCard.bottomAnchor, constant: -12), waveform.heightAnchor.constraint(greaterThanOrEqualToConstant: 85)])
        left.addArrangedSubview(waveCard)
        let specCard = glassCard(); specCard.setContentHuggingPriority(.defaultLow, for: .vertical); specCard.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        let specHeader = NSView(); specHeader.translatesAutoresizingMaskIntoConstraints = false; specCard.addSubview(specHeader)
        let specTitle = sectionLabel("СПЕКТР · левый канал · выделите время"); specTitle.translatesAutoresizingMaskIntoConstraints = false; specHeader.addSubview(specTitle)
        scale.selectedSegment = 1; scale.target = self; scale.action = #selector(changeScale); scale.translatesAutoresizingMaskIntoConstraints = false; specHeader.addSubview(scale)
        paletteSelect.addItems(withTitles: ["Палитра: зелёная", "Палитра: огненная", "Палитра: серая"])
        thresholdSelect.addItems(withTitles: ["Порог: −100 dBFS", "Порог: −80 dBFS", "Порог: −60 dBFS"])
        let reset = NSButton(title: "Весь трек", target: self, action: #selector(resetSpectrum))
        for view in [paletteSelect, thresholdSelect, reset] { view.translatesAutoresizingMaskIntoConstraints = false; specHeader.addSubview(view) }
        paletteSelect.target = self; paletteSelect.action = #selector(settingsChanged)
        thresholdSelect.target = self; thresholdSelect.action = #selector(settingsChanged)
        NSLayoutConstraint.activate([paletteSelect.leadingAnchor.constraint(equalTo: specHeader.leadingAnchor), paletteSelect.bottomAnchor.constraint(equalTo: specHeader.bottomAnchor), paletteSelect.widthAnchor.constraint(equalToConstant: 175), thresholdSelect.leadingAnchor.constraint(equalTo: paletteSelect.trailingAnchor, constant: 8), thresholdSelect.bottomAnchor.constraint(equalTo: specHeader.bottomAnchor), thresholdSelect.widthAnchor.constraint(equalToConstant: 175), reset.trailingAnchor.constraint(equalTo: specHeader.trailingAnchor), reset.bottomAnchor.constraint(equalTo: specHeader.bottomAnchor)])
        spectrum.translatesAutoresizingMaskIntoConstraints = false; spectrum.wantsLayer = true; spectrum.layer?.cornerRadius = 8; specCard.addSubview(spectrum)
        NSLayoutConstraint.activate([specHeader.leadingAnchor.constraint(equalTo: specCard.leadingAnchor, constant: 14), specHeader.trailingAnchor.constraint(equalTo: specCard.trailingAnchor, constant: -14), specHeader.topAnchor.constraint(equalTo: specCard.topAnchor, constant: 10), specHeader.heightAnchor.constraint(equalToConstant: 64), specTitle.leadingAnchor.constraint(equalTo: specHeader.leadingAnchor), specTitle.topAnchor.constraint(equalTo: specHeader.topAnchor), scale.trailingAnchor.constraint(equalTo: specHeader.trailingAnchor), scale.topAnchor.constraint(equalTo: specHeader.topAnchor), scale.widthAnchor.constraint(equalToConstant: 300), spectrum.leadingAnchor.constraint(equalTo: specCard.leadingAnchor, constant: 12), spectrum.trailingAnchor.constraint(equalTo: specCard.trailingAnchor, constant: -12), spectrum.topAnchor.constraint(equalTo: specHeader.bottomAnchor, constant: 8), spectrum.bottomAnchor.constraint(equalTo: specCard.bottomAnchor, constant: -12), spectrum.heightAnchor.constraint(greaterThanOrEqualToConstant: 240), specCard.heightAnchor.constraint(greaterThanOrEqualToConstant: 300)])
        left.addArrangedSubview(specCard)
        timeline.target = self; timeline.action = #selector(panSpectrum); timeline.isContinuous = false
        timeline.toolTip = "Положение увеличенного интервала в треке"
        left.addArrangedSubview(timeline)

        let playerCard = glassCard(); playerCard.heightAnchor.constraint(equalToConstant: 100).isActive = true
        playButton.title = "▶"; playButton.target = self; playButton.action = #selector(togglePlay); playButton.translatesAutoresizingMaskIntoConstraints = false; playerCard.addSubview(playButton)
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold); titleLabel.textColor = fg; titleLabel.lineBreakMode = .byTruncatingMiddle; titleLabel.translatesAutoresizingMaskIntoConstraints = false; playerCard.addSubview(titleLabel)
        detailsLabel.font = .systemFont(ofSize: 10); detailsLabel.textColor = muted; detailsLabel.translatesAutoresizingMaskIntoConstraints = false; playerCard.addSubview(detailsLabel)
        timeLabel.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular); timeLabel.textColor = muted; timeLabel.alignment = .right; timeLabel.translatesAutoresizingMaskIntoConstraints = false; playerCard.addSubview(timeLabel)
        progress.translatesAutoresizingMaskIntoConstraints = false; progress.target = self; progress.action = #selector(seekChanged); progress.isContinuous = true; progress.controlSize = .small; playerCard.addSubview(progress)
        NSLayoutConstraint.activate([playButton.leadingAnchor.constraint(equalTo: playerCard.leadingAnchor, constant: 14), playButton.centerYAnchor.constraint(equalTo: playerCard.centerYAnchor), playButton.widthAnchor.constraint(equalToConstant: 38), titleLabel.leadingAnchor.constraint(equalTo: playButton.trailingAnchor, constant: 12), titleLabel.topAnchor.constraint(equalTo: playerCard.topAnchor, constant: 17), titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: timeLabel.leadingAnchor, constant: -8), detailsLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor), detailsLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 3), detailsLabel.trailingAnchor.constraint(lessThanOrEqualTo: progress.leadingAnchor, constant: -8), timeLabel.trailingAnchor.constraint(equalTo: playerCard.trailingAnchor, constant: -14), timeLabel.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor), timeLabel.widthAnchor.constraint(equalToConstant: 95), progress.leadingAnchor.constraint(equalTo: detailsLabel.leadingAnchor), progress.trailingAnchor.constraint(equalTo: playerCard.trailingAnchor, constant: -14), progress.topAnchor.constraint(equalTo: detailsLabel.bottomAnchor, constant: 4), progress.bottomAnchor.constraint(lessThanOrEqualTo: playerCard.bottomAnchor, constant: -11)])
        left.addArrangedSubview(playerCard)
        let qCard = glassCard(); qCard.heightAnchor.constraint(equalToConstant: 176).isActive = true
        addText("VU-МЕТР · RMS / dBFS", parent: qCard, x: 16, y: 140, w: 260, size: 12, color: muted, weight: .semibold)
        vuMeter.translatesAutoresizingMaskIntoConstraints = false; qCard.addSubview(vuMeter)
        NSLayoutConstraint.activate([vuMeter.leadingAnchor.constraint(equalTo:qCard.leadingAnchor,constant:16),vuMeter.trailingAnchor.constraint(equalTo:qCard.trailingAnchor,constant:-16),vuMeter.topAnchor.constraint(equalTo:qCard.topAnchor,constant:44),vuMeter.bottomAnchor.constraint(equalTo:qCard.bottomAnchor,constant:-16)])
        right.addArrangedSubview(qCard)
        let mCard = glassCard(); mCard.setContentHuggingPriority(.defaultLow, for: .vertical)
        let mh = sectionLabel("ИНФОРМАЦИЯ О ФАЙЛЕ"); mh.translatesAutoresizingMaskIntoConstraints = false; mCard.addSubview(mh)
        let scroll = NSScrollView(); scroll.translatesAutoresizingMaskIntoConstraints = false; scroll.hasVerticalScroller = true; scroll.hasHorizontalScroller = false; scroll.horizontalScrollElasticity = .none; scroll.autohidesScrollers = true; scroll.drawsBackground = false; scroll.borderType = .noBorder
        metadata.frame = NSRect(x: 0, y: 0, width: 280, height: 700); metadata.isVerticallyResizable = true; metadata.isHorizontallyResizable = false; metadata.autoresizingMask = [.width]; metadata.minSize = NSSize(width: 0, height: 700); metadata.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude); metadata.drawsBackground = false; metadata.isEditable = false; metadata.textColor = fg; metadata.font = .monospacedSystemFont(ofSize: 10, weight: .regular); metadata.string = "Метаданные появятся после открытия аудио."; metadata.textContainer?.widthTracksTextView = true; metadata.textContainer?.containerSize = NSSize(width: 250, height: CGFloat.greatestFiniteMagnitude); scroll.documentView = metadata; mCard.addSubview(scroll)
        NSLayoutConstraint.activate([mh.leadingAnchor.constraint(equalTo: mCard.leadingAnchor, constant: 16), mh.topAnchor.constraint(equalTo: mCard.topAnchor, constant: 14), scroll.leadingAnchor.constraint(equalTo: mCard.leadingAnchor, constant: 10), scroll.trailingAnchor.constraint(equalTo: mCard.trailingAnchor, constant: -8), scroll.topAnchor.constraint(equalTo: mh.bottomAnchor, constant: 12), scroll.bottomAnchor.constraint(equalTo: mCard.bottomAnchor, constant: -10), mCard.heightAnchor.constraint(greaterThanOrEqualToConstant: 350)])
        right.addArrangedSubview(mCard)
        spectrum.onRangeChanged = { [weak self] range in self?.waveform.selectedRange = range; self?.timeline.doubleValue = range.lowerBound / max(0.000001,1-(range.upperBound-range.lowerBound)) }
        let exports = NSMenu(title:"Экспорт")
        let mainMenu = NSMenu()
        let fileItem = NSMenuItem(title:"Экспорт",action:nil,keyEquivalent:"")
        for (title,action) in [("Сохранить спектр в PNG…",#selector(exportSpectrum)),("Сохранить форму сигнала в PNG…",#selector(exportWaveform))] {
            let item = NSMenuItem(title:title,action:action,keyEquivalent:""); item.target = self; exports.addItem(item)
        }
        fileItem.submenu = exports; mainMenu.addItem(fileItem); NSApp.mainMenu = mainMenu
        resizeViews()
        window.makeKeyAndOrderFront(nil)
        
    }
    @objc func resizeViews() {
        if let clip = metadata.superview as? NSClipView {
            metadata.setFrameSize(NSSize(width:clip.bounds.width,height:max(700,metadata.frame.height)))
            metadata.textContainer?.containerSize = NSSize(width:max(1,clip.bounds.width-10),height:CGFloat.greatestFiniteMagnitude)
            clip.scroll(to:NSPoint(x:0,y:clip.bounds.origin.y))
        }
    }
    @objc func openFile() {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.audio, .mp3, .mpeg4Audio, .wav, .aiff]; panel.allowsMultipleSelection = false; panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }; loadAudio(url)
    }
    func loadAudio(_ url: URL) {
        analysisGeneration += 1
        let generation = analysisGeneration
        let didAccess = url.startAccessingSecurityScopedResource()
        titleLabel.stringValue = url.lastPathComponent
        detailsLabel.stringValue = "Декодирование аудио…"
        metadata.string = "Читаем параметры файла…"
        do {
            let p = try AVAudioPlayer(contentsOf: url); p.isMeteringEnabled = true; player = p; openedURL = url; exportButtons.forEach { $0.isHidden = false }
            timeLabel.stringValue = "00:00 / \(clock(p.duration))"
            let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
            let size = (attrs[.size] as? NSNumber)?.intValue ?? 0
            let ext = url.pathExtension.uppercased()
            let duration = p.duration
            var streamBitrate: UInt32 = 0
            var propertySize = UInt32(MemoryLayout<UInt32>.size)
            var bitrate = 0
            var fileID: AudioFileID?
            if AudioFileOpenURL(url as CFURL, .readPermission, 0, &fileID) == noErr, let fileID {
                if AudioFileGetProperty(fileID, kAudioFilePropertyBitRate, &propertySize, &streamBitrate) == noErr { bitrate = Int(streamBitrate / 1000) }
                AudioFileClose(fileID)
            }
            if bitrate == 0, duration > 0 { bitrate = Int((Double(size) * 8 / duration / 1000).rounded()) }
            let bitrateLabel = bitrate > 0 ? "\(ext) · ≈ \(bitrate) kbps" : ext
            let bitrateSourceText = streamBitrate > 0 ? "из потока" : "расчётный"
            qualityDetails.stringValue = ext == "MP3" ? "MP3 · \(bitrate) kbps · \(bitrateSourceText)" : "\(ext) · \(bitrate) kbps · \(bitrateSourceText)"
            metadata.string = ["Файл: \(url.lastPathComponent)", "Формат: \(bitrateLabel)", "Размер: \(String(format: "%.2f МБ", Double(size)/1_048_576))", "Длительность: \(String(format: "%.2f сек", duration))", "Средний битрейт: ≈ \(bitrate) kbps (расчётный)", "Теги: загружаются…"].joined(separator: "\n\n")
            metadata.needsDisplay = true
            let asset = AVURLAsset(url: url)
            Task { @MainActor in
                let tracks = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
                var rate = 0.0, channels: UInt32 = 0, bits: UInt32 = 0, encodedBitrate: Double = 0
                if let descriptions = try? await tracks.first?.load(.formatDescriptions), let description = descriptions.first,
                   let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee {
                    rate = asbd.mSampleRate; channels = asbd.mChannelsPerFrame; bits = asbd.mBitsPerChannel
                    encodedBitrate = Double(asbd.mBytesPerPacket) * 8 * rate / Double(max(1, asbd.mFramesPerPacket))
                }
                let common = (try? await asset.load(.commonMetadata)) ?? []
                var tags: [String] = []
                for item in common { if let key = item.commonKey?.rawValue, let value = try? await item.load(.stringValue) { tags.append("\(key): \(value)") } }
                let actualBitrate = encodedBitrate > 0 ? Int((encodedBitrate / 1000).rounded()) : bitrate
                let bitrateSource = encodedBitrate > 0 ? "из аудиопотока" : "расчёт по размеру файла"
                let shownBitrate = actualBitrate > 0 ? "\(actualBitrate) kbps" : "не определён"
                let values = ["Файл: \(url.lastPathComponent)", "Формат / кодек: \(ext) · \(shownBitrate)", "Размер: \(String(format: "%.2f МБ", Double(size)/1_048_576))", "Длительность: \(String(format: "%.2f сек", duration))", "Частота дискретизации: \(Int(rate)) Гц", "Каналы: \(channels == 2 ? "Стерео" : "Моно") (\(channels))", "Разрядность: \(bits == 0 ? "не применяется / не указана" : "\(bits) бит")", "Битрейт: \(shownBitrate) (\(bitrateSource))", "Теги: \(tags.isEmpty ? "нет встроенных тегов" : tags.joined(separator: ", "))"]
                metadata.string = values.joined(separator: "\n\n")
                detailsLabel.stringValue = "\(channels == 2 ? "Стерео" : "Моно")  ·  \(String(format: "%.1f кГц", rate/1000))  ·  \(clock(duration))"
            }
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    // Decode directly to planar float at the original rate, retaining channels.
                    let audioFile = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
                    let targetFormat = audioFile.processingFormat
                    guard let output = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: AVAudioFrameCount(audioFile.length)) else { throw NSError(domain: "AudioScope", code: 2, userInfo: [NSLocalizedDescriptionKey: "Не удалось выделить аудиобуфер"]) }
                    try audioFile.read(into: output)
                    guard output.frameLength > 0, let channel = output.floatChannelData?[0] else { throw NSError(domain: "AudioScope", code: 4, userInfo: [NSLocalizedDescriptionKey: "Декодер вернул пустой аудиобуфер"]) }
                    let samples = Array(UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
                    let cutoff: Double? = nil
                    DispatchQueue.main.async {
                        guard self.analysisGeneration == generation else { return }
                        guard self.analysisGeneration == generation else { return }
                        self.spectrum.setSamples(samples, sampleRate: targetFormat.sampleRate)
                        self.waveform.samples = samples
                        if let cutoff {
                            self.qualityLabel.stringValue = String(format:"Срез ≈ %.1f кГц",cutoff/1000)
                            let range = cutoff < 16500 ? "128–192" : cutoff < 18500 ? "128–256" : "192–320"
                            self.qualityDetails.stringValue = "Ориентир MP3: \(range) kbps · низкая уверенность"
                            self.qualityDetails.toolTip = "Эвристика по спаду спектра. Мастеринг и настройки кодера могут давать такой же срез; исходный битрейт не установлен."
                        } else {
                            self.qualityLabel.stringValue = "Срез не обнаружен"
                            self.qualityDetails.stringValue = "Битрейт источника по спектру не определён"
                        }

                    }
                } catch {
                    let message = error.localizedDescription
                    DispatchQueue.main.async {
                        self.metadata.string = "Файл: \(url.lastPathComponent)\n\nНе удалось прочитать аудиоданные:\n\(message)"
                        self.detailsLabel.stringValue = "Ошибка декодирования аудио"
                        self.showError(message)
                    }
                }
                if didAccess { url.stopAccessingSecurityScopedResource() }
            }
        } catch { if didAccess { url.stopAccessingSecurityScopedResource() }; showError(error.localizedDescription) }
    }
    @objc func togglePlay() { guard let p = player else { return }; if p.isPlaying { p.pause(); vuMeter.levels = [-60,-60]; playButton.title = "▶" } else { p.play(); playButton.title = "Ⅱ"; timer?.invalidate(); timer = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: true) { [weak self] _ in guard let self, let p = self.player else { return }; p.updateMeters(); self.vuMeter.levels = (0..<p.numberOfChannels).map { p.averagePower(forChannel:$0) }; self.timeLabel.stringValue = "\(self.clock(p.currentTime)) / \(self.clock(p.duration))"; self.progress.doubleValue = p.duration > 0 ? p.currentTime / p.duration : 0; if !p.isPlaying { self.playButton.title = "▶"; self.timer?.invalidate() } } } }
    @objc func seekChanged() { guard let p = player, progress.maxValue > 0 else { return }; p.currentTime = min(p.duration, max(0, progress.doubleValue * p.duration)); timeLabel.stringValue = "\(clock(p.currentTime)) / \(clock(p.duration))" }
    @objc func panSpectrum() {
        let span = spectrum.timeRange.upperBound-spectrum.timeRange.lowerBound
        let start = timeline.doubleValue*(1-span)
        spectrum.timeRange = start...(start+span); waveform.selectedRange = spectrum.timeRange; spectrum.updateScale()
    }
    @objc func exportSpectrum() { exportPNG(spectrum, name:"Спектрограмма.png") }
    @objc func exportWaveform() {
        let selected = waveform.selectedRange
        waveform.selectedRange = 0...1
        defer { waveform.selectedRange = selected }
        exportPNG(waveform, name:"Форма сигнала.png")
    }
    func exportPNG(_ view:NSView,name:String) {
        let panel = NSSavePanel(); panel.nameFieldStringValue = name; panel.allowedContentTypes = [.png]
        guard panel.runModal() == .OK,let url = panel.url,let rep = view.bitmapImageRepForCachingDisplay(in:view.bounds) else { return }
        view.cacheDisplay(in:view.bounds,to:rep)
        do { if let data = rep.representation(using:.png,properties:[:]) { try data.write(to:url) } } catch { showError(error.localizedDescription) }
    }
    @objc func settingsChanged() { spectrum.palette = paletteSelect.indexOfSelectedItem; spectrum.floorDB = [-100,-80,-60][thresholdSelect.indexOfSelectedItem]; spectrum.updateScale() }
    @objc func resetSpectrum() { spectrum.resetZoom() }
    @objc func changeScale() { spectrum.logarithmic = scale.selectedSegment == 0; spectrum.updateScale() }
    func clock(_ t: Double) -> String { String(format: "%02d:%02d", Int(t)/60, Int(t)%60) }
    func showError(_ message: String) { let a = NSAlert(); a.messageText = "Не удалось открыть аудиофайл"; a.informativeText = message; a.runModal() }
    let fg = NSColor(calibratedRed: 0.91, green: 0.93, blue: 0.88, alpha: 1), muted = NSColor(calibratedRed: 0.55, green: 0.59, blue: 0.53, alpha: 1), green = NSColor(calibratedRed: 0.72, green: 0.95, blue: 0.42, alpha: 1)
    func label(_ text: String, _ size: CGFloat, _ weight: NSFont.Weight, _ color: NSColor? = nil) -> NSTextField { let l = NSTextField(labelWithString: text); l.font = .systemFont(ofSize: size, weight: weight); l.textColor = color ?? fg; return l }
    func button(_ title: String, action: Selector) -> NSButton { let b = AnimatedButton(title: title, target: self, action: action); b.bezelStyle = .rounded; b.font = .systemFont(ofSize: 12, weight: .semibold); b.contentTintColor = NSColor(calibratedRed: 0.06, green: 0.08, blue: 0.06, alpha: 1); b.wantsLayer = true; b.layer?.backgroundColor = NSColor(calibratedRed: 0.77, green: 0.98, blue: 0.55, alpha: 1).cgColor; b.layer?.cornerRadius = 10; b.layer?.shadowColor = NSColor(calibratedRed: 0.7, green: 0.95, blue: 0.42, alpha: 0.35).cgColor; b.layer?.shadowRadius = 9; b.layer?.shadowOpacity = 0.5; return b }
    func section(_ text: String, parent: NSView, y: CGFloat) { addText(text, parent: parent, x: 0, y: y, w: 250, size: 11, color: fg, weight: .semibold) }
    func sectionLabel(_ text: String) -> NSTextField { label(text, 10, .semibold, fg) }
    func addText(_ text: String, parent: NSView, x: CGFloat, y: CGFloat, w: CGFloat, size: CGFloat, color: NSColor, weight: NSFont.Weight = .regular) { let l = label(text, size, weight, color); l.frame = NSRect(x: x, y: y, width: w, height: 18); parent.addSubview(l) }
    func card(parent: NSView, y: CGFloat, height: CGFloat) -> NSView { let v = NSView(frame: NSRect(x: 0, y: y, width: 285, height: height)); v.wantsLayer = true; v.layer?.backgroundColor = NSColor(calibratedRed: 0.09, green: 0.105, blue: 0.09, alpha: 1).cgColor; v.layer?.cornerRadius = 10; parent.addSubview(v); return v }
    func glassCard() -> NSView {
        let v = NSView(); v.translatesAutoresizingMaskIntoConstraints = false; v.wantsLayer = true
        v.layer?.backgroundColor = NSColor(calibratedRed: 0.105, green: 0.13, blue: 0.12, alpha: 1).cgColor
        v.layer?.cornerRadius = 12; v.layer?.masksToBounds = true; v.layer?.borderWidth = 1
        v.layer?.borderColor = NSColor(calibratedWhite: 1, alpha: 0.16).cgColor
        return v
    }
    func addLine(_ parent: NSView, y: CGFloat) { let v = NSView(frame: NSRect(x: 30, y: y, width: 1120, height: 1)); v.wantsLayer = true; v.layer?.backgroundColor = NSColor(calibratedWhite: 0.19, alpha: 1).cgColor; parent.addSubview(v) }
}

final class VUMeterView: NSView {
    var smoothed: [Float] = [-60,-60]

    var levels: [Float] = [-60,-60] { didSet {
        for channel in 0..<min(2,levels.count) { smoothed[channel] += 0.25*(levels[channel]-smoothed[channel]) }
        needsDisplay = true
    } }
    override func draw(_ rect:NSRect) {
        for channel in 0..<min(2,max(1,levels.count)) {
            let y = bounds.height-CGFloat(channel+1)*34
            let value = levels[min(channel,levels.count-1)]
            let fraction = CGFloat(min(1,max(0,(value+60)/60)))
            NSColor(calibratedWhite:0.06,alpha:1).setFill(); NSRect(x:24,y:y,width:max(1,bounds.width-28),height:16).fill()
            let width = max(1,bounds.width-28)
            for segment in 0..<40 where CGFloat(segment)/40 < fraction {
                (segment > 36 ? NSColor.systemRed : segment > 30 ? NSColor.systemYellow : NSColor.systemGreen).setFill()
                NSRect(x:24+CGFloat(segment)*width/40,y:y,width:width/40-2,height:16).fill()
            }
            let attrs:[NSAttributedString.Key:Any] = [.font:NSFont.monospacedSystemFont(ofSize:11,weight:.medium),.foregroundColor:NSColor.white]
            ((channel == 0 ? "L" : "R") as NSString).draw(at:NSPoint(x:0,y:y),withAttributes:attrs)
            (String(format:"%.1f dBFS",value) as NSString).draw(at:NSPoint(x:24,y:y-15),withAttributes:attrs)
        }
    }
}

final class WaveformView: NSView {
    var selectedRange: ClosedRange<Double> = 0...1 { didSet { needsDisplay = true } }
    var envelope: [(Float,Float)] = []
    var samples: [Float] = [] {
        didSet {
            let count = 1600
            envelope = (0..<count).map { index in
                let start = index*samples.count/count, end = (index+1)*samples.count/count
                guard start < end else { return (0,0) }
                var low: Float = 0, high: Float = 0
                for i in start..<end { low = min(low,samples[i]); high = max(high,samples[i]) }
                return (low,high)
            }
            needsDisplay = true
        }
    }
    override func draw(_ rect: NSRect) {
        NSColor(calibratedWhite: 0.045, alpha: 1).setFill(); bounds.fill()
        guard !envelope.isEmpty else { return }
        let path = NSBezierPath(); path.lineWidth = 1
        for (i, pair) in envelope.enumerated() {
            let x = CGFloat(i)*bounds.width/CGFloat(envelope.count)
            path.move(to: NSPoint(x:x,y:bounds.midY+CGFloat(pair.0)*bounds.height*0.45))
            path.line(to: NSPoint(x:x,y:bounds.midY+CGFloat(pair.1)*bounds.height*0.45))
        }
        NSColor(calibratedRed:0.72,green:0.95,blue:0.42,alpha:1).setStroke(); path.stroke()
        if selectedRange != 0...1 {
            NSColor.systemBlue.withAlphaComponent(0.3).setFill()
            NSRect(x:bounds.width*selectedRange.lowerBound,y:0,width:bounds.width*(selectedRange.upperBound-selectedRange.lowerBound),height:bounds.height).fill()
        }
    }
}
final class AnimatedButton: NSButton {
    var fillColor = NSColor(calibratedRed:0.72,green:0.94,blue:0.44,alpha:1)
    private let buttonTitle: String
    override var title: String { get { buttonTitle } set {} }
    init(title: String, target: AnyObject?, action: Selector?) {
        buttonTitle = title
        super.init(frame: .zero)
        self.target = target; self.action = action
        setButtonType(.momentaryPushIn)
        isBordered = false
        wantsLayer = true
        layer?.backgroundColor = NSColor(calibratedRed: 0.72, green: 0.94, blue: 0.44, alpha: 1).cgColor
        layer?.cornerRadius = 10
        layer?.borderWidth = 1
        layer?.borderColor = NSColor(calibratedRed: 0.85, green: 1, blue: 0.68, alpha: 0.8).cgColor
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    override func draw(_ dirtyRect: NSRect) {
        fillColor.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 10, yRadius: 10).fill()
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12, weight: .bold), .foregroundColor: NSColor(calibratedRed: 0.04, green: 0.07, blue: 0.03, alpha: 1)]
        let text = (buttonTitle as NSString).size(withAttributes: attrs)
        (buttonTitle as NSString).draw(at: NSPoint(x: (bounds.width - text.width)/2, y: (bounds.height - text.height)/2), withAttributes: attrs)
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil))
    }
    override func mouseEntered(with event: NSEvent) {
        NSAnimationContext.runAnimationGroup { context in context.duration = 0.16; context.allowsImplicitAnimation = true; layer?.transform = CATransform3DMakeScale(1.025, 1.025, 1); layer?.shadowRadius = 14; layer?.shadowOpacity = 0.78 }
    }
    override func mouseExited(with event: NSEvent) {
        NSAnimationContext.runAnimationGroup { context in context.duration = 0.18; context.allowsImplicitAnimation = true; layer?.transform = CATransform3DIdentity; layer?.shadowRadius = 9; layer?.shadowOpacity = 0.5 }
    }
    override func mouseDown(with event: NSEvent) {
        NSAnimationContext.runAnimationGroup { context in context.duration = 0.07; context.allowsImplicitAnimation = true; layer?.transform = CATransform3DMakeScale(0.975, 0.975, 1) }
        super.mouseDown(with: event)
        NSAnimationContext.runAnimationGroup { context in context.duration = 0.12; context.allowsImplicitAnimation = true; layer?.transform = CATransform3DIdentity }
    }
    override func performClick(_ sender: Any?) {
        guard let action else { return }
        _ = NSApp.sendAction(action, to: target, from: self)
    }
}
func estimate(_ samples: [Float], rate: Double) -> Int {
    guard !samples.isEmpty else { return 0 }
    let peak = samples.reduce(Float(0)) { max($0, abs($1)) }
    let sampleStep = max(1, samples.count / 100_000)
    var sumSquares: Double = 0, count = 0
    for i in stride(from: 0, to: samples.count, by: sampleStep) { let v = Double(samples[i]); sumSquares += v * v; count += 1 }
    let rms = sqrt(sumSquares / Double(max(1, count)))
    let crest = 20 * log10(Double(max(peak, 0.000001)) / max(rms, 0.000001))
    let clippingPenalty = peak >= 0.999 ? 30 : 0
    let dynamicScore = min(25, max(0, Int(crest * 2)))
    let rateScore = rate >= 44_100 ? 25 : rate >= 32_000 ? 18 : rate >= 22_050 ? 12 : 6
    let peakScore = peak >= 0.999 ? 0 : peak > 0.01 ? 20 : 10
    return min(100, max(0, 30 + rateScore + dynamicScore + peakScore - clippingPenalty))
}
let app = NSApplication.shared
final class AppLifetime: NSObject {
    let delegate = AudioScopeApp()
}
let appLifetime = AppLifetime()
app.delegate = appLifetime.delegate
app.run()
