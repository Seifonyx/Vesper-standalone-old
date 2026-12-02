import AVFoundation
import Foundation
@testable import Vesper

/// Answers requests from the test instead of the network.
final class MockURLProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (Int, Data, [String: String]))?
    nonisolated(unsafe) static var requests: [URLRequest] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.requests.append(request)
        guard let handler = Self.handler, let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        do {
            let (code, data, headers) = try handler(request)
            let response = HTTPURLResponse(url: url, statusCode: code, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}

    static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        return URLSession(configuration: config)
    }

    static func reset() {
        handler = nil
        requests = []
    }
}

func queryItems(_ url: URL?) -> [String: String] {
    var out: [String: String] = [:]
    for item in URLComponents(url: url!, resolvingAgainstBaseURL: false)?.queryItems ?? [] { out[item.name] = item.value }
    return out
}

/// A sine tone, compressed as AAC: `.aac` gives a raw ADTS stream (as radio sends), `.m4a` a normal file.
func writeAACTone(to url: URL, hz: Double, seconds: Double, rate: Double = 44_100) throws {
    let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate, AVNumberOfChannelsKey: 2,
                                   AVEncoderBitRateKey: 128_000]
    let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
    let format = file.processingFormat
    let total = AVAudioFrameCount(seconds * rate)
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: total)!
    buffer.frameLength = total
    for ch in 0..<Int(format.channelCount) {
        let d = buffer.floatChannelData![ch]
        for i in 0..<Int(total) { d[i] = Float(0.5 * sin(2 * Double.pi * hz * Double(i) / rate)) }
    }
    try file.write(from: buffer)
}

func frequency(of samples: [Float], rate: Double) -> Double {
    var crossings = 0
    for i in 1..<samples.count where (samples[i - 1] < 0) != (samples[i] < 0) { crossings += 1 }
    return Double(crossings) / 2 / (Double(samples.count) / rate)
}

func rms(_ samples: ArraySlice<Float>) -> Double {
    guard !samples.isEmpty else { return 0 }
    return sqrt(samples.reduce(0) { $0 + Double($1) * Double($1) } / Double(samples.count))
}

func leftChannel(_ buffers: [AVAudioPCMBuffer]) -> [Float] {
    buffers.flatMap { b in Array(UnsafeBufferPointer(start: b.floatChannelData![0], count: Int(b.frameLength))) }
}
