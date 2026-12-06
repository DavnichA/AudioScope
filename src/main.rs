#![cfg_attr(target_os = "windows", windows_subsystem = "windows")]
mod system_language;

use eframe::egui;
use rodio::{OutputStream, Sink, Source};
use rustfft::{FftPlanner, num_complex::Complex};
use std::{
    path::PathBuf,
    sync::{Arc, mpsc},
};
struct SharedSource {
    data: Arc<Vec<f32>>,
    cursor: usize,
    channels: u16,
    rate: u32,
}
impl Iterator for SharedSource {
    type Item = f32;
    fn next(&mut self) -> Option<f32> {
        let value = self.data.get(self.cursor).copied();
        if value.is_some() {
            self.cursor += 1;
        }
        value
    }
}
impl Source for SharedSource {
    fn current_frame_len(&self) -> Option<usize> {
        None
    }
    fn channels(&self) -> u16 {
        self.channels
    }
    fn sample_rate(&self) -> u32 {
        self.rate
    }
    fn total_duration(&self) -> Option<std::time::Duration> {
        Some(std::time::Duration::from_secs_f64(
            self.data.len() as f64 / self.channels as f64 / self.rate as f64,
        ))
    }
    fn try_seek(&mut self, pos: std::time::Duration) -> Result<(), rodio::source::SeekError> {
        self.cursor = ((pos.as_secs_f64() * self.rate as f64) as usize * self.channels as usize)
            .min(self.data.len());
        Ok(())
    }
}
struct Audio {
    path: PathBuf,
    samples: Arc<Vec<f32>>,
    rate: u32,
    channels: u16,
    spectrum: Vec<f32>,
    wave: Vec<(f32, f32)>,
    tags: Vec<(String, String)>,
    file_size: u64,
    bits: Option<u32>,
    overview: Vec<f32>,
    fft_size: usize,
}
fn decode(path: PathBuf) -> Result<Audio, String> {
    let started = std::time::Instant::now();
    let file = std::fs::File::open(&path).map_err(|e| e.to_string())?;
    let stream = symphonia::core::io::MediaSourceStream::new(Box::new(file), Default::default());
    let mut hint = symphonia::core::probe::Hint::new();
    if let Some(ext) = path.extension().and_then(|v| v.to_str()) {
        hint.with_extension(ext);
    }
    let mut probe = symphonia::default::get_probe()
        .format(&hint, stream, &Default::default(), &Default::default())
        .map_err(|e| e.to_string())?;
    let track = probe.format.default_track().ok_or("No audio track")?;
    let id = track.id;
    let mut decoder = symphonia::default::get_codecs()
        .make(&track.codec_params, &Default::default())
        .map_err(|e| e.to_string())?;
    let mut rate = 0;
    let mut channels = 0;
    let mut samples = Vec::new();
    loop {
        let packet = match probe.format.next_packet() {
            Ok(p) => p,
            Err(symphonia::core::errors::Error::IoError(e))
                if e.kind() == std::io::ErrorKind::UnexpectedEof =>
            {
                break;
            }
            Err(e) => return Err(e.to_string()),
        };
        if packet.track_id() != id {
            continue;
        }
        let decoded = decoder.decode(&packet).map_err(|e| e.to_string())?;
        rate = decoded.spec().rate;
        channels = decoded.spec().channels.count() as u16;
        let mut buffer = symphonia::core::audio::SampleBuffer::<f32>::new(
            decoded.capacity() as u64,
            *decoded.spec(),
        );
        buffer.copy_interleaved_ref(decoded);
        samples.extend_from_slice(buffer.samples());
    }
    let decoded_at = started.elapsed();
    if samples.is_empty() || channels == 0 || rate == 0 {
        return Err("Empty or invalid audio stream".into());
    }
    let mono: Vec<f32> = samples.chunks(channels as usize).map(|x| x[0]).collect();
    let (spectrum, overview) = analyse(&samples, channels, 1024);
    let wave = (0..1000)
        .map(|x| {
            let a = x * mono.len() / 1000;
            let b = (x + 1) * mono.len() / 1000;
            mono[a..b]
                .iter()
                .fold((0f32, 0f32), |(lo, hi), &v| (lo.min(v), hi.max(v)))
        })
        .collect();
    let mut tags = Vec::new();
    let mut bits = None;
    if let Ok(file) = std::fs::File::open(&path) {
        let stream =
            symphonia::core::io::MediaSourceStream::new(Box::new(file), Default::default());
        let mut hint = symphonia::core::probe::Hint::new();
        if let Some(ext) = path.extension().and_then(|v| v.to_str()) {
            hint.with_extension(ext);
        }
        if let Ok(mut probe) = symphonia::default::get_probe().format(
            &hint,
            stream,
            &Default::default(),
            &Default::default(),
        ) {
            bits = probe
                .format
                .default_track()
                .and_then(|t| t.codec_params.bits_per_sample);
            if let Some(metadata) = probe.metadata.get() {
                if let Some(revision) = metadata.current() {
                    for tag in revision.tags() {
                        tags.push((tag.key.clone(), tag.value.to_string()));
                    }
                }
            }
            if let Some(revision) = probe.format.metadata().current() {
                for tag in revision.tags() {
                    tags.push((tag.key.clone(), tag.value.to_string()));
                }
            }
        }
    }
    let file_size = std::fs::metadata(&path).map(|v| v.len()).unwrap_or(0);
    eprintln!(
        "AudioScope: decode {:?}, total {:?}",
        decoded_at,
        started.elapsed()
    );
    Ok(Audio {
        path,
        samples: Arc::new(samples),
        rate,
        channels,
        spectrum,
        wave,
        tags,
        file_size,
        bits,
        overview,
        fft_size: 1024,
    })
}
fn analyse(samples: &[f32], channels: u16, n: usize) -> (Vec<f32>, Vec<f32>) {
    let mono: Vec<f32> = samples.chunks(channels as usize).map(|v| v[0]).collect();
    let bins = n / 2;
    let mut planner = FftPlanner::new();
    let fft = planner.plan_fft_forward(n);
    let columns = mono.len().div_ceil(bins).max(1);
    let mut spectrum = vec![-120f32; columns * bins];
    let window: Vec<f32> = (0..n)
        .map(|i| 0.5 - 0.5 * (std::f32::consts::TAU * i as f32 / (n - 1) as f32).cos())
        .collect();
    let gain: f32 = window.iter().sum();
    let mut buf = vec![Complex::new(0f32, 0f32); n];
    let mut scratch = vec![Complex::new(0f32, 0f32); fft.get_inplace_scratch_len()];
    for x in 0..columns {
        for i in 0..n {
            buf[i] = Complex::new(
                mono.get(x * bins + i).copied().unwrap_or(0.) * window[i],
                0.,
            );
        }
        fft.process_with_scratch(&mut buf, &mut scratch);
        for k in 0..bins {
            spectrum[x * bins + k] = 20. * (2. * buf[k].norm() / gain).max(1e-6).log10();
        }
    }
    let mut overview = vec![-120f32; 1000 * bins];
    for x in 0..1000 {
        let first = x * columns / 1000;
        let last = ((x + 1) * columns / 1000).max(first + 1).min(columns);
        for frame in first..last {
            for k in 0..bins {
                overview[x * bins + k] = overview[x * bins + k].max(spectrum[frame * bins + k]);
            }
        }
    }
    (spectrum, overview)
}
fn wave_bitmap(wave: &[(f32, f32)]) -> egui::ColorImage {
    let width = wave.len();
    let scale = width as f32 / 1000.;
    let height = (180. * scale).round() as usize;
    let mut image = egui::ColorImage::new([width, height], egui::Color32::from_rgb(13, 20, 16));
    for (x, (lo, hi)) in wave.iter().enumerate() {
        let top = ((90. - hi * 80.) * scale).clamp(0., (height - 1) as f32) as usize;
        let bottom = ((90. - lo * 80.) * scale).clamp(0., (height - 1) as f32) as usize;
        for y in top..=bottom {
            image.pixels[y * width + x] = egui::Color32::LIGHT_GREEN;
        }
    }
    image
}
fn raster_text(image: &mut egui::ColorImage, text: &str, x: f32, y: f32) {
    use ab_glyph::{Font, ScaleFont};
    let font = ab_glyph::FontRef::try_from_slice(epaint_default_fonts::HACK_REGULAR).unwrap();
    let scale = image.size[0] as f32 / 1072.;
    let scaled = font.as_scaled(12. * scale);
    let mut cursor = x;
    for c in text.chars() {
        let id = scaled.glyph_id(c);
        let glyph =
            id.with_scale_and_position(12. * scale, ab_glyph::point(cursor, y + 11. * scale));
        cursor += scaled.h_advance(id);
        if let Some(outlined) = font.outline_glyph(glyph) {
            let bounds = outlined.px_bounds();
            outlined.draw(|gx, gy, coverage| {
                let px = bounds.min.x as i32 + gx as i32;
                let py = bounds.min.y as i32 + gy as i32;
                if px >= 0
                    && py >= 0
                    && (px as usize) < image.size[0]
                    && (py as usize) < image.size[1]
                {
                    let i = py as usize * image.size[0] + px as usize;
                    let old = image.pixels[i];
                    image.pixels[i] = egui::Color32::from_rgb(
                        (old.r() as f32 * (1. - coverage) + 225. * coverage) as u8,
                        (old.g() as f32 * (1. - coverage) + 232. * coverage) as u8,
                        (old.b() as f32 * (1. - coverage) + 225. * coverage) as u8,
                    );
                }
            });
        }
    }
}
fn frequency_ticks(rate: u32, n: usize, height: f32, logarithmic: bool) -> Vec<(f32, f32, bool)> {
    let bins = n / 2;
    let target = (height / 22.).max(2.);
    let stride = ((bins as f32 / target).ceil() as usize)
        .max(1)
        .next_power_of_two();
    let minor = (stride / 4).max(1);
    let mut ticks = Vec::new();
    let mut previous = -100.;
    for bin in (0..=bins).step_by(minor) {
        let hz = bin as f32 * rate as f32 / n as f32;
        if logarithmic && hz < 20. {
            continue;
        }
        let f = if logarithmic {
            (hz / 20.).ln() / ((rate as f32 / 2.) / 20.).ln()
        } else {
            bin as f32 / bins as f32
        };
        if !(0. ..=1.).contains(&f) {
            continue;
        }
        let major = bin % stride == 0 && (f * height - previous) >= 18.;
        if major {
            previous = f * height;
        }
        ticks.push((hz, f, major));
    }
    ticks
}
fn draw_rulers(
    ui: &egui::Ui,
    plot: egui::Rect,
    rate: u32,
    n: usize,
    logarithmic: bool,
    duration: f32,
    start: f32,
    span: f32,
) {
    let painter = ui.painter();
    let stroke = egui::Stroke::new(1f32, egui::Color32::from_gray(155));
    painter.line_segment([plot.left_top(), plot.left_bottom()], stroke);
    painter.line_segment([plot.left_bottom(), plot.right_bottom()], stroke);
    for (hz, f, major) in frequency_ticks(rate, n, plot.height(), logarithmic) {
        let y = plot.bottom() - f * plot.height();
        let length = if major { 10. } else { 4. };
        painter.line_segment(
            [
                egui::pos2(plot.left() - length, y),
                egui::pos2(plot.left(), y),
            ],
            stroke,
        );
        if major {
            painter.text(
                egui::pos2(
                    plot.left() - 14.,
                    y.clamp(plot.top() + 7., plot.bottom() - 7.),
                ),
                egui::Align2::RIGHT_CENTER,
                format!("{hz:.0}"),
                egui::FontId::monospace(11.),
                egui::Color32::LIGHT_GRAY,
            );
        }
    }
    for i in 0..=50 {
        let x = plot.left() + plot.width() * i as f32 / 50.;
        let major = i % 10 == 0;
        painter.line_segment(
            [
                egui::pos2(x, plot.bottom()),
                egui::pos2(x, plot.bottom() + if major { 7. } else { 3. }),
            ],
            stroke,
        );
        if major {
            let t = duration * (start + span * i as f32 / 50.);
            painter.text(
                egui::pos2(x, plot.bottom() + 10.),
                if i == 0 {
                    egui::Align2::LEFT_TOP
                } else if i == 50 {
                    egui::Align2::RIGHT_TOP
                } else {
                    egui::Align2::CENTER_TOP
                },
                format!("{:02}:{:05.2}", t as u32 / 60, t % 60.),
                egui::FontId::monospace(11.),
                egui::Color32::LIGHT_GRAY,
            );
        }
    }
}
fn add_rulers(
    plot: egui::ColorImage,
    rate: u32,
    fft_size: usize,
    logarithmic: bool,
    duration: f32,
    start: f32,
    span: f32,
) -> egui::ColorImage {
    let width = plot.size[0];
    let height = plot.size[1];
    let scale = width as f32 / 1000.;
    let left = (72. * scale) as usize;
    let bottom = (28. * scale) as usize;
    let total = width + left;
    let mut image = egui::ColorImage::new(
        [total, height + bottom],
        egui::Color32::from_rgb(25, 32, 29),
    );
    for y in 0..height {
        image.pixels[y * total + left..(y + 1) * total]
            .copy_from_slice(&plot.pixels[y * width..(y + 1) * width]);
    }
    for (hz, f, major) in frequency_ticks(rate, fft_size, height as f32 / scale, logarithmic) {
        let y = ((1. - f) * (height - 1) as f32)
            .round()
            .clamp(0., (height - 1) as f32) as usize;
        for x in left - (if major { 11. } else { 5. } * scale) as usize..left {
            image.pixels[y * total + x] = egui::Color32::from_gray(190);
        }
        if major {
            raster_text(
                &mut image,
                &format!("{hz:.0}"),
                2. * scale,
                (y as f32 - 6. * scale).clamp(0., height as f32 - 14. * scale),
            );
        }
    }
    for y in 0..height {
        image.pixels[y * total + left - 1] = egui::Color32::from_gray(150);
    }
    for i in 0..=50 {
        let x = left + i * (width - 1) / 50;
        let major = i % 10 == 0;
        for y in height..height + (if major { 9. } else { 5. } * scale) as usize {
            image.pixels[y * total + x] = egui::Color32::from_gray(180);
        }
        if major {
            let time = duration * (start + span * i as f32 / 50.);
            raster_text(
                &mut image,
                &format!("{:02}:{:05.2}", time as u32 / 60, time % 60.),
                (x as f32 - 25. * scale).clamp(left as f32, total as f32 - 64. * scale),
                height as f32 + 11. * scale,
            );
        }
    }

    image
}
struct App {
    lang: usize,
    audio: Option<Audio>,
    rx: Option<mpsc::Receiver<Result<Audio, String>>>,
    status: String,
    texture: Option<egui::TextureHandle>,
    floor: f32,
    logarithmic: bool,
    palette: usize,
    start: f32,
    span: f32,
    selection_anchor: Option<f32>,
    seek_preview: Option<f32>,
    fft_size: usize,
    fft_rx: Option<mpsc::Receiver<(usize, Vec<f32>, Vec<f32>)>>,
    wave_texture: Option<egui::TextureHandle>,
    stream: Option<OutputStream>,
    sink: Option<Sink>,
}
impl Default for App {
    fn default() -> Self {
        Self {
            lang: system_language::interface_language(),
            audio: None,
            rx: None,
            status: String::new(),
            texture: None,
            floor: -100.,
            logarithmic: false,
            palette: 0,
            start: 0.,
            span: 1.,
            selection_anchor: None,
            seek_preview: None,
            fft_size: 1024,
            fft_rx: None,
            wave_texture: None,
            stream: None,
            sink: None,
        }
    }
}
impl App {
    fn text<'a>(&self, en: &'a str, ru: &'a str, uk: &'a str) -> &'a str {
        [en, ru, uk][self.lang]
    }
    fn color(&self, t: f32) -> egui::Color32 {
        let t = t.clamp(0., 1.);
        if self.palette == 2 {
            return egui::Color32::from_gray((t * 255.) as u8);
        }
        if self.palette == 1 {
            return egui::Color32::from_rgb(
                (t * 3.).min(1.).mul_add(255., 0.) as u8,
                ((t * 3. - 1.).clamp(0., 1.) * 255.) as u8,
                ((t * 3. - 2.).clamp(0., 1.) * 255.) as u8,
            );
        }
        let stops = [
            (0f32, [10f32, 25., 35.]),
            (0.3, [0., 64., 58.]),
            (0.6, [0., 180., 12.]),
            (0.82, [210., 230., 0.]),
            (1., [255., 80., 0.]),
        ];
        for pair in stops.windows(2) {
            let (a, ca) = pair[0];
            let (b, cb) = pair[1];
            if t <= b {
                let u = (t - a) / (b - a);
                return egui::Color32::from_rgb(
                    (ca[0] + u * (cb[0] - ca[0])) as u8,
                    (ca[1] + u * (cb[1] - ca[1])) as u8,
                    (ca[2] + u * (cb[2] - ca[2])) as u8,
                );
            }
        }
        egui::Color32::RED
    }

    fn bitmap(&self) -> egui::ColorImage {
        self.bitmap_sized(1000, 512)
    }
    fn bitmap_sized(&self, width: usize, height: usize) -> egui::ColorImage {
        let a = self.audio.as_ref().unwrap();
        let mut im = egui::ColorImage::new([width, height], egui::Color32::BLACK);
        let bins = a.fft_size / 2;
        let columns = a.spectrum.len() / bins;
        let mut lut = [egui::Color32::BLACK; 256];
        for (i, c) in lut.iter_mut().enumerate() {
            *c = self.color(i as f32 / 255.);
        }
        for x in 0..width {
            let first = (((self.start + self.span * x as f32 / width as f32) * columns as f32)
                as usize)
                .min(columns - 1);
            let last = (((self.start + self.span * (x + 1) as f32 / width as f32) * columns as f32)
                as usize)
                .max(first + 1)
                .min(columns);
            for y in 0..height {
                let bin = if self.logarithmic {
                    ((20f32
                        * ((a.rate as f32 / 2.) / 20.)
                            .powf((height - 1 - y) as f32 / (height - 1) as f32))
                        / (a.rate as f32 / 2.)
                        * (bins - 1) as f32) as usize
                } else {
                    (height - 1 - y) * (bins - 1) / (height - 1)
                };
                let db = if self.start == 0. && self.span == 1. && width == 1000 {
                    a.overview[x * bins + bin.min(bins - 1)]
                } else {
                    (first..last)
                        .map(|frame| a.spectrum[frame * bins + bin.min(bins - 1)])
                        .fold(-120f32, f32::max)
                };
                let value =
                    ((db - self.floor) / (-20. - self.floor) * 255.).clamp(0., 255.) as usize;
                im.pixels[y * width + x] = lut[value];
            }
        }
        im
    }

    fn load_audio_file(&mut self, ctx: &egui::Context, path: PathBuf) {
        if let Some(sink) = self.sink.take() {
            sink.stop();
        }
        let (tx, rx) = mpsc::channel();
        self.rx = Some(rx);
        self.status.clear();
        let ctx = ctx.clone();
        std::thread::spawn(move || {
            let _ = tx.send(decode(path));
            ctx.request_repaint();
        });
    }

    fn export(&mut self, wave: bool) {
        if let Some(a) = &self.audio {
            if let Some(path) = rfd::FileDialog::new()
                .set_file_name(if wave { "waveform.png" } else { "spectrum.png" })
                .save_file()
            {
                let im = if wave {
                    let frames = a.samples.len() / a.channels as usize;
                    let envelope: Vec<(f32, f32)> = (0..3000)
                        .map(|x| {
                            let first = x * frames / 3000;
                            let last = (x + 1) * frames / 3000;
                            let mut lo = 0f32;
                            let mut hi = 0f32;
                            for i in first..last {
                                let v = a.samples[i * a.channels as usize];
                                lo = lo.min(v);
                                hi = hi.max(v);
                            }
                            (lo, hi)
                        })
                        .collect();
                    wave_bitmap(&envelope)
                } else {
                    add_rulers(
                        self.bitmap_sized(3000, 1536),
                        a.rate,
                        a.fft_size,
                        self.logarithmic,
                        a.samples.len() as f32 / a.channels as f32 / a.rate as f32,
                        self.start,
                        self.span,
                    )
                };
                let mut out = image::RgbImage::new(im.size[0] as u32, im.size[1] as u32);
                for (x, y, pixel) in out.enumerate_pixels_mut() {
                    let c = im.pixels[y as usize * im.size[0] + x as usize];
                    *pixel = image::Rgb([c.r(), c.g(), c.b()]);
                }
                if let Err(error) = out.save(path) {
                    self.status = error.to_string();
                }
            }
        }
    }
}
impl eframe::App for App {
    fn update(&mut self, ctx: &egui::Context, _: &mut eframe::Frame) {
        if let Some(rx) = &self.fft_rx {
            if let Ok((n, spectrum, overview)) = rx.try_recv() {
                if let Some(a) = &mut self.audio {
                    a.fft_size = n;
                    a.spectrum = spectrum;
                    a.overview = overview;
                }
                self.texture = None;
                self.fft_rx = None;
            }
        }
        if let Some(rx) = &self.rx {
            if let Ok(result) = rx.try_recv() {
                match result {
                    Ok(a) => {
                        self.audio = Some(a);
                        self.seek_preview = None;
                        self.wave_texture = None;
                        self.fft_size = 1024;
                        self.fft_rx = None;
                        self.texture = None;
                        self.status.clear();
                        self.start = 0.;
                        self.span = 1.;
                    }
                    Err(e) => self.status = e,
                }
                self.rx = None;
            }
        }
        if let Some(path) = ctx.input(|input| {
            input
                .raw
                .dropped_files
                .iter()
                .find_map(|file| file.path.as_ref().filter(|path| path.is_file()).cloned())
        }) {
            self.load_audio_file(ctx, path);
        }

        egui::TopBottomPanel::top("header")
            .frame(
                egui::Frame::new()
                    .fill(egui::Color32::from_rgb(34, 42, 37))
                    .inner_margin(12.),
            )
            .show(ctx, |ui| {
                ui.horizontal(|ui| {
                    ui.heading("AudioScope");
                    egui::ComboBox::from_id_salt("language")
                        .selected_text(["English", "Русский", "Українська"][self.lang])
                        .show_ui(ui, |ui| {
                            for (i, l) in ["English", "Русский", "Українська"].iter().enumerate()
                            {
                                ui.selectable_value(&mut self.lang, i, *l);
                            }
                        });
                    if ui
                        .add(
                            egui::Button::new(
                                egui::RichText::new(self.text(
                                    "Open audio",
                                    "Открыть аудио",
                                    "Відкрити аудіо",
                                ))
                                .color(egui::Color32::BLACK),
                            )
                            .fill(egui::Color32::from_rgb(191, 241, 126)),
                        )
                        .clicked()
                    {
                        if let Some(p) = rfd::FileDialog::new()
                            .add_filter("Audio", &["mp3", "wav", "flac", "ogg", "m4a", "aiff"])
                            .pick_file()
                        {
                            self.load_audio_file(ctx, p);
                        }
                    }
                    if self.audio.is_some() {
                        if ui
                            .add(
                                egui::Button::new(self.text(
                                    "Save spectrum",
                                    "Сохранить спектр",
                                    "Зберегти спектр",
                                ))
                                .fill(egui::Color32::from_rgb(47, 91, 115)),
                            )
                            .clicked()
                        {
                            self.export(false)
                        }
                        if ui
                            .add(
                                egui::Button::new(self.text(
                                    "Save waveform",
                                    "Сохранить сигнал",
                                    "Зберегти сигнал",
                                ))
                                .fill(egui::Color32::from_rgb(47, 91, 115)),
                            )
                            .clicked()
                        {
                            self.export(true)
                        }
                    }
                });
            });
        egui::SidePanel::right("inspector")
            .frame(
                egui::Frame::new()
                    .fill(egui::Color32::from_rgb(25, 32, 29))
                    .inner_margin(12.),
            )
            .default_width(300.)
            .min_width(300.)
            .max_width(380.)
            .resizable(false)
            .show(ctx, |ui| {
                egui::Frame::group(ui.style())
                    .corner_radius(12.)
                    .fill(egui::Color32::from_rgb(34, 42, 37))
                    .inner_margin(14.)
                    .show(ui, |ui| {
                        ui.set_min_width(ui.available_width());
                        ui.set_height(152.);
                        ui.heading(self.text("VU meter", "VU-метр", "VU-метр"));
                        ui.add_space(16.);
                        for ch in 0..2 {
                            let db = if let (Some(a), Some(sink)) = (&self.audio, &self.sink) {
                                if sink.is_paused() {
                                    -60.
                                } else {
                                    let first =
                                        (sink.get_pos().as_secs_f32() * a.rate as f32) as usize;
                                    let mut sum = 0f32;
                                    let mut count = 0;
                                    for f in first..first + 2048 {
                                        if let Some(v) = a.samples.get(
                                            f * a.channels as usize
                                                + ch.min(a.channels as usize - 1),
                                        ) {
                                            sum += v * v;
                                            count += 1;
                                        }
                                    }
                                    10. * (sum / count.max(1) as f32).max(1e-6).log10()
                                }
                            } else {
                                -60.
                            };
                            ui.horizontal(|ui| {
                                ui.label(
                                    egui::RichText::new(if ch == 0 { "L" } else { "R" })
                                        .monospace(),
                                );
                                let (rect, _) = ui.allocate_exact_size(
                                    egui::vec2((ui.available_width() - 48.).max(70.), 22.),
                                    egui::Sense::hover(),
                                );
                                ui.painter().rect_filled(
                                    rect,
                                    3.,
                                    egui::Color32::from_rgb(13, 20, 16),
                                );
                                let fraction = ((db + 60.) / 60.).clamp(0., 1.);
                                for i in 0..40 {
                                    let left = rect.left() + rect.width() * i as f32 / 40.;
                                    let color = if i as f32 / 40. >= fraction {
                                        egui::Color32::from_rgb(39, 48, 40)
                                    } else if i >= 36 {
                                        egui::Color32::from_rgb(245, 90, 70)
                                    } else if i >= 30 {
                                        egui::Color32::from_rgb(239, 210, 70)
                                    } else {
                                        egui::Color32::from_rgb(175, 229, 112)
                                    };
                                    ui.painter().rect_filled(
                                        egui::Rect::from_min_size(
                                            egui::pos2(left, rect.top()),
                                            egui::vec2((rect.width() / 40. - 2.).max(1.), 18.),
                                        ),
                                        1.,
                                        color,
                                    );
                                }
                                ui.label(egui::RichText::new(format!("{db:.1}")).monospace());
                            });
                            ui.add_space(8.);
                        }
                    });
                ui.add_space(12.);
                egui::Frame::group(ui.style())
                    .corner_radius(12.)
                    .fill(egui::Color32::from_rgb(34, 42, 37))
                    .inner_margin(14.)
                    .show(ui, |ui| {
                        ui.set_min_width(ui.available_width());
                        ui.heading(self.text(
                            "File information",
                            "Информация о файле",
                            "Інформація про файл",
                        ));
                        ui.add_space(16.);
                        if let Some(a) = &self.audio {
                            let duration =
                                a.samples.len() as f64 / a.channels as f64 / a.rate as f64;
                            let size = a.file_size;
                            let rows = [
                                (
                                    self.text("File", "Файл", "Файл"),
                                    a.path.file_name().unwrap().to_string_lossy().into_owned(),
                                ),
                                (
                                    self.text("Format", "Формат", "Формат"),
                                    a.path
                                        .extension()
                                        .unwrap_or_default()
                                        .to_string_lossy()
                                        .to_uppercase(),
                                ),
                                (
                                    self.text("Size", "Размер", "Розмір"),
                                    format!("{:.2} MB", size as f64 / 1048576.),
                                ),
                                (
                                    self.text("Duration", "Длительность", "Тривалість"),
                                    format!("{:.2} s", duration),
                                ),
                                (
                                    self.text(
                                        "Sample rate",
                                        "Частота дискретизации",
                                        "Частота дискретизації",
                                    ),
                                    format!("{} Hz", a.rate),
                                ),
                                (
                                    self.text("Bit depth", "Разрядность", "Бітова глибина"),
                                    a.bits.map(|v| format!("{v} bit")).unwrap_or_else(|| {
                                        self.text("Not specified", "Не указана", "Не вказана")
                                            .into()
                                    }),
                                ),
                                (
                                    self.text("Channels", "Каналы", "Канали"),
                                    format!("{}", a.channels),
                                ),
                                (
                                    self.text(
                                        "Average bitrate (estimated)",
                                        "Средний битрейт (расчётный)",
                                        "Середній бітрейт (розрахунковий)",
                                    ),
                                    format!("{:.0} kbps", size as f64 * 8. / duration / 1000.),
                                ),
                            ];
                            let scroll_style = &mut ui.style_mut().spacing.scroll;
                            scroll_style.floating = false;
                            scroll_style.bar_inner_margin = 14.;
                            scroll_style.bar_outer_margin = 0.;
                            scroll_style.bar_width = 7.;
                            egui::ScrollArea::vertical()
                                .auto_shrink([false, false])
                                .show(ui, |ui| {
                                    ui.set_max_width(ui.available_width());
                                    for (k, v) in rows {
                                        ui.label(egui::RichText::new(k).color(egui::Color32::GRAY));
                                        ui.add(egui::Label::new(v).wrap());
                                        ui.add_space(12.);
                                    }
                                    for (key, value) in &a.tags {
                                        let name = match key.to_lowercase().as_str() {
                                            "title" => self.text("Title", "Название", "Назва"),
                                            "artist" => {
                                                self.text("Artist", "Исполнитель", "Виконавець")
                                            }
                                            "album" => self.text("Album", "Альбом", "Альбом"),
                                            "albumartist" => self.text(
                                                "Album artist",
                                                "Исполнитель альбома",
                                                "Виконавець альбому",
                                            ),
                                            "tracknumber" => self.text(
                                                "Track number",
                                                "Номер трека",
                                                "Номер треку",
                                            ),
                                            "discnumber" => self.text(
                                                "Disc number",
                                                "Номер диска",
                                                "Номер диска",
                                            ),
                                            "date" | "year" => self.text("Date", "Дата", "Дата"),
                                            "genre" => self.text("Genre", "Жанр", "Жанр"),
                                            "organization" | "label" => {
                                                self.text("Label", "Лейбл", "Лейбл")
                                            }
                                            "length" => self.text(
                                                "Length (ms)",
                                                "Длительность (мс)",
                                                "Тривалість (мс)",
                                            ),
                                            "barcode" => {
                                                self.text("Barcode", "Штрихкод", "Штрихкод")
                                            }
                                            _ => key,
                                        };
                                        ui.label(
                                            egui::RichText::new(name).color(egui::Color32::GRAY),
                                        );
                                        ui.add(egui::Label::new(value).wrap());
                                        ui.add_space(12.);
                                    }
                                });
                        } else {
                            ui.label(self.text(
                                "No file loaded",
                                "Файл не загружен",
                                "Файл не завантажено",
                            ));
                        }
                    });
            });
        egui::TopBottomPanel::bottom("player")
            .exact_height(105.)
            .frame(
                egui::Frame::new()
                    .fill(egui::Color32::from_rgb(25, 32, 29))
                    .inner_margin(12.),
            )
            .show(ctx, |ui| {
                if let Some(a) = &self.audio {
                    let (channels, rate, samples) = (a.channels, a.rate, a.samples.clone());
                    let duration = samples.len() as f32 / channels as f32 / rate as f32;
                    egui::Frame::group(ui.style())
                        .fill(egui::Color32::from_rgb(34, 42, 37))
                        .corner_radius(12.)
                        .inner_margin(14.)
                        .show(ui, |ui| {
                            ui.set_min_width(ui.available_width());
                            ui.label(
                                self.audio
                                    .as_ref()
                                    .unwrap()
                                    .path
                                    .file_name()
                                    .unwrap()
                                    .to_string_lossy(),
                            );
                            ui.horizontal(|ui| {
                                if ui
                                    .button(if self.sink.as_ref().is_some_and(|s| !s.is_paused()) {
                                        "Ⅱ"
                                    } else {
                                        "▶"
                                    })
                                    .clicked()
                                {
                                    if let Some(s) = &self.sink {
                                        if s.empty() {
                                            let _ = s.try_seek(std::time::Duration::ZERO);
                                        }
                                        if s.is_paused() { s.play() } else { s.pause() }
                                    } else if let Ok((stream, handle)) = OutputStream::try_default()
                                    {
                                        if let Ok(sink) = Sink::try_new(&handle) {
                                            sink.append(SharedSource {
                                                data: samples.clone(),
                                                cursor: 0,
                                                channels,
                                                rate,
                                            });
                                            self.stream = Some(stream);
                                            self.sink = Some(sink);
                                        }
                                    }
                                }
                                // Keep the drag preview independent of the advancing playback clock.
                                // Commit once on release instead of seeking back on every repaint.
                                let playback_pos = self
                                    .sink
                                    .as_ref()
                                    .map(|s| s.get_pos().as_secs_f32())
                                    .unwrap_or(0.);
                                let mut pos = self.seek_preview.unwrap_or(playback_pos);
                                let width = (ui.available_width() - 115.).max(100.);
                                ui.spacing_mut().slider_width = width;
                                let response = ui.add_sized(
                                    [width, 32.],
                                    egui::Slider::new(&mut pos, 0.0..=duration).show_value(false),
                                );
                                if response.is_pointer_button_down_on() {
                                    self.seek_preview = Some(pos);
                                } else if self.seek_preview.is_some() || response.changed() {
                                    let destination =
                                        self.seek_preview.take().unwrap_or(pos).clamp(0., duration);
                                    if let Some(sink) = &self.sink {
                                        let _ = sink.try_seek(std::time::Duration::from_secs_f32(
                                            destination,
                                        ));
                                    }
                                    pos = destination;
                                }
                                let time = format!(
                                    "{:02}:{:02} / {:02}:{:02}",
                                    pos as u32 / 60,
                                    pos as u32 % 60,
                                    duration as u32 / 60,
                                    duration as u32 % 60
                                );
                                ui.label(egui::RichText::new(time).monospace());
                            });
                        });
                }
            });
        egui::CentralPanel::default()
            .frame(
                egui::Frame::new()
                    .fill(egui::Color32::from_rgb(25, 32, 29))
                    .inner_margin(12.),
            )
            .show(ctx, |ui| {
                if self.rx.is_some() {
                    ui.horizontal(|ui| {
                        ui.spinner();
                        ui.label(self.text(
                            "Loading and analysing audio…",
                            "Загрузка и анализ аудио…",
                            "Завантаження й аналіз аудіо…",
                        ));
                    });
                } else if !self.status.is_empty() {
                    ui.label(&self.status);
                }
                if self.audio.is_none() {
                    ui.centered_and_justified(|ui| {
                        ui.label(self.text(
                            "Open or drop an audio file",
                            "Откройте или перетащите аудиофайл",
                            "Відкрийте або перетягніть аудіофайл",
                        ));
                    });
                    return;
                }
                if self.wave_texture.is_none() {
                    let a = self.audio.as_ref().unwrap();
                    self.wave_texture = Some(ctx.load_texture(
                        "waveform",
                        wave_bitmap(&a.wave),
                        egui::TextureOptions::NEAREST,
                    ));
                }
                let a = self.audio.as_ref().unwrap();
                egui::Frame::group(ui.style())
                    .fill(egui::Color32::from_rgb(34, 42, 37))
                    .corner_radius(12.)
                    .inner_margin(14.)
                    .show(ui, |ui| {
                        ui.set_height(152.);
                        ui.heading(self.text("Waveform", "Форма сигнала", "Форма сигналу"));
                        let duration = a.samples.len() as f32 / a.channels as f32 / a.rate as f32;
                        ui.label(format!(
                            "{} {} · {} {} · {:.2} {}",
                            a.rate,
                            self.text("Hz", "Гц", "Гц"),
                            a.channels,
                            self.text("ch", "кан.", "кан."),
                            duration,
                            self.text("s", "с", "с")
                        ));
                        let rect = ui
                            .add(
                                egui::Image::new(self.wave_texture.as_ref().unwrap())
                                    .maintain_aspect_ratio(false)
                                    .fit_to_exact_size(egui::vec2(ui.available_width(), 90.)),
                            )
                            .rect;
                        if self.span < 0.999 {
                            ui.painter().rect_filled(
                                egui::Rect::from_min_max(
                                    egui::pos2(rect.left() + rect.width() * self.start, rect.top()),
                                    egui::pos2(
                                        rect.left() + rect.width() * (self.start + self.span),
                                        rect.bottom(),
                                    ),
                                ),
                                0.,
                                egui::Color32::from_rgba_unmultiplied(60, 140, 250, 65),
                            );
                        }
                    });
                ui.add_space(12.);

                egui::Frame::group(ui.style())
                    .fill(egui::Color32::from_rgb(34, 42, 37))
                    .corner_radius(12.)
                    .inner_margin(14.)
                    .show(ui, |ui| {
                        ui.heading(self.text("Spectrogram", "Спектрограмма", "Спектрограма"));
                        ui.horizontal_wrapped(|ui| {
                            ui.label(self.text("Palette", "Палитра", "Палітра"));
                            let old = self.palette;
                            egui::ComboBox::from_id_salt("palette")
                                .selected_text(
                                    [
                                        ["Green", "Fire", "Gray"],
                                        ["Зелёная", "Огненная", "Серая"],
                                        ["Зелена", "Вогняна", "Сіра"],
                                    ][self.lang][self.palette],
                                )
                                .show_ui(ui, |ui| {
                                    for (i, l) in [
                                        ["Green", "Fire", "Gray"],
                                        ["Зелёная", "Огненная", "Серая"],
                                        ["Зелена", "Вогняна", "Сіра"],
                                    ][self.lang]
                                        .iter()
                                        .enumerate()
                                    {
                                        ui.selectable_value(&mut self.palette, i, *l);
                                    }
                                });
                            let old_fft = self.fft_size;
                            egui::ComboBox::from_id_salt("fft_size")
                                .selected_text(format!("FFT {}", self.fft_size))
                                .show_ui(ui, |ui| {
                                    for n in [
                                        32, 64, 128, 256, 512, 1024, 2048, 4096, 8192, 16384, 32768,
                                    ] {
                                        ui.selectable_value(&mut self.fft_size, n, n.to_string());
                                    }
                                });
                            if old_fft != self.fft_size {
                                if let Some(a) = &self.audio {
                                    let samples = a.samples.clone();
                                    let channels = a.channels;
                                    let n = self.fft_size;
                                    let (tx, rx) = mpsc::channel();
                                    self.fft_rx = Some(rx);
                                    let context = ctx.clone();
                                    std::thread::spawn(move || {
                                        let (s, o) = analyse(&samples, channels, n);
                                        let _ = tx.send((n, s, o));
                                        context.request_repaint();
                                    });
                                }
                            }
                            if self.fft_rx.is_some() {
                                ui.spinner();
                            }
                            let old_floor = self.floor;
                            egui::ComboBox::from_id_salt("floor")
                                .selected_text(format!("{} dBFS", self.floor))
                                .show_ui(ui, |ui| {
                                    for v in [-100f32, -80., -60.] {
                                        ui.selectable_value(
                                            &mut self.floor,
                                            v,
                                            format!("{v} dBFS"),
                                        );
                                    }
                                });
                            let old_log = self.logarithmic;
                            egui::ComboBox::from_id_salt("frequency_scale")
                                .selected_text(if self.logarithmic {
                                    self.text("Logarithmic", "Логарифмическая", "Логарифмічна")
                                } else {
                                    self.text("Linear", "Линейная", "Лінійна")
                                })
                                .show_ui(ui, |ui| {
                                    ui.selectable_value(
                                        &mut self.logarithmic,
                                        false,
                                        ["Linear", "Линейная", "Лінійна"][self.lang],
                                    );
                                    ui.selectable_value(
                                        &mut self.logarithmic,
                                        true,
                                        ["Logarithmic", "Логарифмическая", "Логарифмічна"]
                                            [self.lang],
                                    );
                                });
                            if old_floor != self.floor || old_log != self.logarithmic {
                                self.texture = None;
                            }
                            if old != self.palette {
                                self.texture = None;
                            }
                            if ui
                                .button(self.text("Full track", "Весь трек", "Увесь трек"))
                                .clicked()
                            {
                                self.start = 0.;
                                self.span = 1.;
                                self.texture = None;
                            }
                        });
                        if self.texture.is_none() {
                            self.texture = Some(ctx.load_texture(
                                "spectrum",
                                self.bitmap_sized(3000, 1536),
                                egui::TextureOptions::NEAREST,
                            ));
                        }
                        let size = egui::vec2(
                            ui.available_width(),
                            (ui.available_height() - if self.span < 0.99999 { 36. } else { 0. })
                                .max(100.),
                        );
                        let (outer, response) = ui.allocate_exact_size(size, egui::Sense::drag());
                        let plot_rect = egui::Rect::from_min_max(
                            egui::pos2(outer.left() + 52., outer.top()),
                            egui::pos2(outer.right(), outer.bottom() - 26.),
                        );
                        ui.painter().image(
                            self.texture.as_ref().unwrap().id(),
                            plot_rect,
                            egui::Rect::from_min_max(egui::Pos2::ZERO, egui::pos2(1., 1.)),
                            egui::Color32::WHITE,
                        );
                        let audio = self.audio.as_ref().unwrap();
                        draw_rulers(
                            ui,
                            plot_rect,
                            audio.rate,
                            audio.fft_size,
                            self.logarithmic,
                            audio.samples.len() as f32 / audio.channels as f32 / audio.rate as f32,
                            self.start,
                            self.span,
                        );
                        if response.drag_started() {
                            self.selection_anchor =
                                ctx.input(|i| i.pointer.press_origin()).map(|p| {
                                    ((p.x - plot_rect.left()) / plot_rect.width()).clamp(0., 1.)
                                });
                        }
                        let pointer = ctx
                            .input(|i| i.pointer.latest_pos())
                            .map(|p| ((p.x - plot_rect.left()) / plot_rect.width()).clamp(0., 1.));
                        if let (Some(anchor), Some(end)) = (self.selection_anchor, pointer) {
                            ui.painter().rect_filled(
                                egui::Rect::from_x_y_ranges(
                                    (plot_rect.left() + anchor.min(end) * plot_rect.width())
                                        ..=(plot_rect.left() + anchor.max(end) * plot_rect.width()),
                                    plot_rect.y_range(),
                                ),
                                0.,
                                egui::Color32::from_rgba_unmultiplied(60, 140, 250, 65),
                            );
                            if response.drag_stopped() {
                                if (end - anchor).abs() > 0.005 {
                                    self.start += self.span * anchor.min(end);
                                    self.span = (self.span * (end - anchor).abs()).max(0.0001);
                                    self.start = self.start.clamp(0., 1. - self.span);
                                    self.texture = None;
                                }
                                self.selection_anchor = None;
                            }
                        }
                        if self.span < 0.99999 {
                            let max = (1. - self.span).max(0.);
                            ui.spacing_mut().slider_width = (ui.available_width() - 110.).max(100.);
                            if ui
                                .add(
                                    egui::Slider::new(&mut self.start, 0.0..=max)
                                        .show_value(false)
                                        .text(["Position", "Положение", "Позиція"][self.lang]),
                                )
                                .changed()
                            {
                                self.texture = None;
                            }
                        }
                    });
                ui.add_space(12.);
            });
        if self
            .sink
            .as_ref()
            .is_some_and(|s| !s.is_paused() && !s.empty())
        {
            ctx.request_repaint_after(std::time::Duration::from_millis(33));
        }
        if ctx.input(|input| !input.raw.hovered_files.is_empty()) {
            let painter = ctx.layer_painter(egui::LayerId::new(
                egui::Order::Foreground,
                egui::Id::new("file_drop_overlay"),
            ));
            let rect = ctx.screen_rect();
            painter.rect_filled(rect, 0., egui::Color32::from_black_alpha(185));
            painter.text(
                rect.center(),
                egui::Align2::CENTER_CENTER,
                self.text(
                    "Drop an audio file here",
                    "Перетащите сюда аудиофайл",
                    "Перетягніть сюди аудіофайл",
                ),
                egui::FontId::proportional(24.),
                egui::Color32::LIGHT_GREEN,
            );
        }
        if self.rx.is_some() || self.fft_rx.is_some() {
            ctx.request_repaint_after(std::time::Duration::from_millis(100));
        }
    }
}
fn main() -> eframe::Result {
    if std::env::args().nth(1).as_deref() == Some("--benchmark") {
        let path = PathBuf::from(std::env::args().nth(2).expect("audio path"));
        let a = decode(path).expect("decode");
        eprintln!(
            "{} frames, {} spectral columns",
            a.samples.len() / a.channels as usize,
            a.spectrum.len() / 512
        );
        let mut app = App::default();
        app.audio = Some(a);
        let now = std::time::Instant::now();
        let _ = app.bitmap();
        eprintln!("image: {:?}", now.elapsed());
        return Ok(());
    }

    eframe::run_native(
        "AudioScope",
        eframe::NativeOptions {
            viewport: egui::ViewportBuilder::default()
                .with_drag_and_drop(true)
                .with_icon({
                    let icon = image::load_from_memory(include_bytes!("../assets/icon.png"))
                        .expect("app icon")
                        .to_rgba8();
                    egui::IconData {
                        width: icon.width(),
                        height: icon.height(),
                        rgba: icon.into_raw(),
                    }
                })
                .with_inner_size([1240., 850.])
                .with_min_inner_size([1000., 700.]),
            ..Default::default()
        },
        Box::new(|cc| {
            let mut visuals = egui::Visuals::dark();
            visuals.panel_fill = egui::Color32::from_rgb(25, 32, 29);
            visuals.window_fill = egui::Color32::from_rgb(34, 42, 37);
            visuals.widgets.inactive.bg_fill = egui::Color32::from_rgb(47, 59, 51);
            visuals.selection.bg_fill = egui::Color32::from_rgb(83, 121, 59);
            cc.egui_ctx.set_visuals(visuals);
            let mut style = (*cc.egui_ctx.style()).clone();
            style.spacing.item_spacing = egui::vec2(10., 10.);
            style.spacing.button_padding = egui::vec2(14., 7.);
            style.spacing.interact_size.y = 32.;
            cc.egui_ctx.set_style(style);
            Ok(Box::<App>::default())
        }),
    )
}

#[cfg(test)]
mod checks {
    use super::*;
    #[test]
    fn selectable_fft_sizes_preserve_bin_and_level() {
        for n in [32, 64, 128, 256, 512, 1024, 2048, 4096, 8192, 16384, 32768] {
            let signal: Vec<f32> = (0..n * 2)
                .map(|i| 0.5 * (std::f32::consts::TAU * 3. * i as f32 / n as f32).sin())
                .collect();
            let (spectrum, _) = analyse(&signal, 1, n);
            let (bin, db) = spectrum[..n / 2]
                .iter()
                .enumerate()
                .max_by(|a, b| a.1.total_cmp(b.1))
                .unwrap();
            assert_eq!(bin, 3, "FFT {n}");
            assert!((*db + 6.0206).abs() < 0.05, "FFT {n}: {db}");
        }
    }
    #[test]
    fn wav_decoding_preserves_frequency_and_source_seeks() {
        let path =
            std::env::temp_dir().join(format!("audioscope-check-{}.wav", std::process::id()));
        let rate = 48000u32;
        let count = 4800u32;
        let data_size = count * 2;
        let mut bytes = Vec::new();
        bytes.extend_from_slice(b"RIFF");
        bytes.extend_from_slice(&(36 + data_size).to_le_bytes());
        bytes.extend_from_slice(b"WAVEfmt ");
        bytes.extend_from_slice(&16u32.to_le_bytes());
        bytes.extend_from_slice(&1u16.to_le_bytes());
        bytes.extend_from_slice(&1u16.to_le_bytes());
        bytes.extend_from_slice(&rate.to_le_bytes());
        bytes.extend_from_slice(&(rate * 2).to_le_bytes());
        bytes.extend_from_slice(&2u16.to_le_bytes());
        bytes.extend_from_slice(&16u16.to_le_bytes());
        bytes.extend_from_slice(b"data");
        bytes.extend_from_slice(&data_size.to_le_bytes());
        for i in 0..count {
            let v = (0.5 * (std::f32::consts::TAU * 1500. * i as f32 / rate as f32).sin() * 32767.)
                as i16;
            bytes.extend_from_slice(&v.to_le_bytes());
        }
        std::fs::write(&path, bytes).unwrap();
        let audio = decode(path.clone()).unwrap();
        let _ = std::fs::remove_file(path);
        assert_eq!(audio.rate, rate);
        assert_eq!(audio.samples.len(), count as usize);
        let peak = audio.spectrum[..512]
            .iter()
            .enumerate()
            .max_by(|a, b| a.1.total_cmp(b.1))
            .unwrap();
        assert_eq!(peak.0, 32);
        assert!((*peak.1 + 6.02).abs() < 0.1);
        let mut source = SharedSource {
            data: audio.samples.clone(),
            cursor: 0,
            channels: 1,
            rate,
        };
        source
            .try_seek(std::time::Duration::from_millis(20))
            .unwrap();
        assert_eq!(source.cursor, 960);
        assert_eq!(source.next(), audio.samples.get(960).copied());
    }
}
