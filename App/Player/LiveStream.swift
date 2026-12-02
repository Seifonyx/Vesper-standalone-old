import AVFoundation
import AudioToolbox

/// Shoutcast/Icecast streams put the song title into the audio every `interval` bytes when asked. This takes it out:
/// what comes back is the audio alone, plus any titles found.
struct IcyStripper {
    let interval: Int
    private var untilMeta: Int
    private var metaLeft = 0
    private var readingLength = false
    private var meta = Data()

    init(interval: Int) {
        self.interval = interval
        untilMeta = interval
    }

    mutating func feed(_ data: Data) -> (audio: Data, titles: [String]) {
        guard interval > 0 else { return (data, []) }
        var audio = Data(capacity: data.count)
        var titles: [String] = []
        var i = data.startIndex
        while i < data.endIndex {
            if readingLength {
                metaLeft = Int(data[i]) * 16
                i += 1
                readingLength = false
                meta.removeAll(keepingCapacity: true)
                if metaLeft == 0 { untilMeta = interval }
            } else if metaLeft > 0 {
                let n = min(metaLeft, data.endIndex - i)
                meta.append(data[i..<(i + n)])
                i += n
                metaLeft -= n
                if metaLeft == 0 {
                    if let title = Self.title(in: meta) { titles.append(title) }
                    untilMeta = interval
                }
            } else {
                let n = min(untilMeta, data.endIndex - i)
                audio.append(data[i..<(i + n)])
                i += n
                untilMeta -= n
                if untilMeta == 0 { readingLength = true }
            }
        }
        return (audio, titles)
    }

    /// "StreamTitle='Artist - Song';StreamUrl='';" → "Artist - Song".
    static func title(in meta: Data) -> String? {
        let text = String(decoding: meta, as: UTF8.self).trimmingCharacters(in: CharacterSet(charactersIn: "\0"))
        guard let start = text.range(of: "StreamTitle='") else { return nil }
        let rest = text[start.upperBound...]
        let end = rest.range(of: "';")?.lowerBound ?? rest.endIndex
        let title = rest[..<end].trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? nil : String(title)
    }
}

/// Turns the bytes of an MP3 or AAC stream into audio buffers, as they arrive.
final class StreamDecoder {
    var onBuffer: ((AVAudioPCMBuffer) -> Void)?
    private(set) var outputFormat: AVAudioFormat?

    private var stream: AudioFileStreamID?
    private var inputFormat: AVAudioFormat?
    private var converter: AVAudioConverter?
    private var preferred: AudioStreamBasicDescription?
    private var cookie: Data?

    init(hint: AudioFileTypeID = 0) {
        let me = Unmanaged.passUnretained(self).toOpaque()
        AudioFileStreamOpen(me, { client, stream, property, _ in
            let raw: UnsafeMutableRawPointer? = client
            guard let raw else { return }
            Unmanaged<StreamDecoder>.fromOpaque(raw).takeUnretainedValue().property(stream, property)
        }, { client, bytes, packets, data, descriptions in
            let raw: UnsafeMutableRawPointer? = client
            let d: UnsafeMutablePointer<AudioStreamPacketDescription>? = descriptions
            guard let raw else { return }
            Unmanaged<StreamDecoder>.fromOpaque(raw).takeUnretainedValue().packets(bytes, packets, data, d)
        }, hint, &stream)
    }

    deinit {
        if let stream { AudioFileStreamClose(stream) }
    }

    static func hint(contentType: String?, url: URL) -> AudioFileTypeID {
        let type = (contentType ?? "").lowercased()
        if type.contains("aac") || type.contains("mp4a") || url.pathExtension.lowercased() == "aac" { return kAudioFileAAC_ADTSType }
        if type.contains("mpeg") || type.contains("mp3") || url.pathExtension.lowercased() == "mp3" { return kAudioFileMP3Type }
        return 0
    }

    func feed(_ data: Data) {
        guard let stream, !data.isEmpty else { return }
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            _ = AudioFileStreamParseBytes(stream, UInt32(raw.count), base, [])
        }
    }

    private func property(_ stream: AudioFileStreamID, _ id: AudioFileStreamPropertyID) {
        switch id {
        case kAudioFileStreamProperty_FormatList:
            // HE-AAC lists its full-quality format here; the plain data format would decode at half the rate.
            var size: UInt32 = 0
            var writable: DarwinBoolean = false
            guard AudioFileStreamGetPropertyInfo(stream, id, &size, &writable) == noErr, size > 0 else { return }
            let count = Int(size) / MemoryLayout<AudioFormatListItem>.size
            var list = [AudioFormatListItem](repeating: AudioFormatListItem(), count: count)
            guard AudioFileStreamGetProperty(stream, id, &size, &list) == noErr else { return }
            var index: UInt32 = 0
            var indexSize = UInt32(MemoryLayout<UInt32>.size)
            if AudioFormatGetProperty(kAudioFormatProperty_FirstPlayableFormatFromList, size, &list, &indexSize, &index) == noErr,
               Int(index) < list.count {
                preferred = list[Int(index)].mASBD
            }
        case kAudioFileStreamProperty_MagicCookieData:
            var size: UInt32 = 0
            var writable: DarwinBoolean = false
            guard AudioFileStreamGetPropertyInfo(stream, id, &size, &writable) == noErr, size > 0 else { return }
            var bytes = [UInt8](repeating: 0, count: Int(size))
            if AudioFileStreamGetProperty(stream, id, &size, &bytes) == noErr { cookie = Data(bytes) }
        case kAudioFileStreamProperty_ReadyToProducePackets:
            var asbd = AudioStreamBasicDescription()
            var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            guard AudioFileStreamGetProperty(stream, kAudioFileStreamProperty_DataFormat, &size, &asbd) == noErr else { return }
            if let preferred { asbd = preferred }
            makeConverter(asbd)
        default:
            break
        }
    }

    private func makeConverter(_ asbd: AudioStreamBasicDescription) {
        var description = asbd
        guard let input = AVAudioFormat(streamDescription: &description) else { return }
        let channels = AVAudioChannelCount(max(1, min(2, asbd.mChannelsPerFrame)))
        guard let output = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: asbd.mSampleRate, channels: channels, interleaved: false),
              let converter = AVAudioConverter(from: input, to: output) else { return }
        if let cookie { converter.magicCookie = cookie }
        inputFormat = input
        outputFormat = output
        self.converter = converter
    }

    /// The decoder takes one packet each time it asks for input (handing it several loses all but the first), so
    /// each packet goes in as a buffer of its own, until the decoder has had them all.
    private func packets(_ bytes: UInt32, _ count: UInt32, _ data: UnsafeRawPointer,
                         _ descriptions: UnsafeMutablePointer<AudioStreamPacketDescription>?) {
        guard let converter, let inputFormat, let outputFormat, count > 0, let descriptions else { return }
        var pending: [AVAudioCompressedBuffer] = []
        pending.reserveCapacity(Int(count))
        for i in 0..<Int(count) {
            let d = descriptions[i]
            let size = Int(d.mDataByteSize)
            guard size > 0, Int(d.mStartOffset) + size <= Int(bytes) else { continue }
            let one = AVAudioCompressedBuffer(format: inputFormat, packetCapacity: 1, maximumPacketSize: size)
            memcpy(one.data, data.advanced(by: Int(d.mStartOffset)), size)
            one.byteLength = UInt32(size)
            one.packetCount = 1
            one.packetDescriptions?.pointee = AudioStreamPacketDescription(mStartOffset: 0,
                                                                           mVariableFramesInPacket: d.mVariableFramesInPacket,
                                                                           mDataByteSize: d.mDataByteSize)
            pending.append(one)
        }
        let framesPerPacket = max(1, Int(inputFormat.streamDescription.pointee.mFramesPerPacket))
        let ratio = outputFormat.sampleRate / max(1, inputFormat.sampleRate)
        let capacity = AVAudioFrameCount(Double(pending.count * framesPerPacket) * max(1, ratio) + 4096)
        var next = 0
        for _ in 0..<(pending.count + 4) {
            guard let pcm = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else { return }
            var error: NSError?
            let status = converter.convert(to: pcm, error: &error) { _, inputStatus in
                guard next < pending.count else {
                    inputStatus.pointee = .noDataNow
                    return nil
                }
                inputStatus.pointee = .haveData
                next += 1
                return pending[next - 1]
            }
            if pcm.frameLength > 0 { onBuffer?(pcm) }
            if status == .error || status == .endOfStream { return }
            // Done once every packet is in and the decoder has nothing more to give.
            if next >= pending.count && pcm.frameLength < pcm.frameCapacity { return }
        }
    }
}

/// A live radio station: fetches the stream, takes out titles, decodes, and hands over audio as it comes.
final class LiveStream: NSObject, URLSessionDataDelegate {
    var onBuffer: ((AVAudioPCMBuffer) -> Void)?
    var onTitle: ((String) -> Void)?
    var onEnd: ((Error?) -> Void)?

    private var session: URLSession?
    private var stripper = IcyStripper(interval: 0)
    private var decoder: StreamDecoder?
    private let queue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 1
        q.name = "vesper.radio"
        return q
    }()

    func start(_ url: URL) {
        stop()
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 60 * 60 * 24
        let session = URLSession(configuration: config, delegate: self, delegateQueue: queue)
        var request = URLRequest(url: url)
        request.setValue("1", forHTTPHeaderField: "Icy-MetaData")
        request.setValue(HTTP.userAgent, forHTTPHeaderField: "User-Agent")
        session.dataTask(with: request).resume()
        self.session = session
    }

    func stop() {
        session?.invalidateAndCancel()
        session = nil
        queue.addOperation { [weak self] in
            self?.decoder = nil
            self?.stripper = IcyStripper(interval: 0)
        }
    }

    /// Reads the reply's headers once, before its first bytes: where titles sit, and what kind of audio it is.
    private func setUp(for response: URLResponse?) -> Bool {
        let http = response as? HTTPURLResponse
        if let code = http?.statusCode, !(200..<300).contains(code) {
            onEnd?(SourceError.status(code))
            return false
        }
        let interval = Int(http?.value(forHTTPHeaderField: "icy-metaint") ?? "") ?? 0
        stripper = IcyStripper(interval: interval)
        let decoder = StreamDecoder(hint: StreamDecoder.hint(contentType: http?.value(forHTTPHeaderField: "Content-Type"),
                                                             url: response?.url ?? URL(fileURLWithPath: "/")))
        decoder.onBuffer = { [weak self] in self?.onBuffer?($0) }
        self.decoder = decoder
        return true
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        if decoder == nil {
            guard setUp(for: dataTask.response) else {
                dataTask.cancel()
                return
            }
        }
        let (audio, titles) = stripper.feed(data)
        decoder?.feed(audio)
        for title in titles { onTitle?(title) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error = error as? URLError, error.code == .cancelled { return }
        onEnd?(error)
    }
}
