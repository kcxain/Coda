//
//  Created by Dimitrios Chatzieleftheriou on 26/05/2020.
//  Copyright © 2020 Decimal. All rights reserved.
//

import Foundation

final class NetworkSessionDelegate: NSObject, URLSessionDataDelegate {
    private struct TaskRegistration {
        weak var stream: NetworkDataStream?
        let httpDataSink: ((HTTPAudioDataChunk) -> Void)?
        var cacheRange: HTTPAudioDataRange?
    }

    private let lock = UnfairLock()
    private var registrations: [Int: TaskRegistration] = [:]

    func register(taskIdentifier: Int, stream: NetworkDataStream, httpDataSink: ((HTTPAudioDataChunk) -> Void)?) {
        lock.withLock {
            registrations[taskIdentifier] = TaskRegistration(stream: stream, httpDataSink: httpDataSink, cacheRange: nil)
        }
    }

    func unregister(taskIdentifier: Int) {
        lock.withLock {
            registrations.removeValue(forKey: taskIdentifier)
        }
    }

    func urlSession(_: URLSession,
                    dataTask: URLSessionDataTask,
                    didReceive data: Data)
    {
        let (stream, sink, chunk): (NetworkDataStream?, ((HTTPAudioDataChunk) -> Void)?, HTTPAudioDataChunk?) = lock.withLock {
            guard var reg = registrations[dataTask.taskIdentifier] else { return (nil, nil, nil) }
            var producedChunk: HTTPAudioDataChunk?
            if var range = reg.cacheRange {
                producedChunk = range.consume(data)
                reg.cacheRange = range
                registrations[dataTask.taskIdentifier] = reg
            }
            return (reg.stream, reg.httpDataSink, producedChunk)
        }
        if let chunk { sink?(chunk) }
        stream?.didReceive(data: data,
                           response: dataTask.response as? HTTPURLResponse)
    }

    func urlSession(_: URLSession,
                    task: URLSessionTask,
                    didCompleteWithError error: Error?)
    {
        let stream = lock.withLock {
            registrations.removeValue(forKey: task.taskIdentifier)?.stream
        }
        stream?.didComplete(with: error, response: task.response as? HTTPURLResponse)
    }

    func urlSession(_: URLSession,
                    dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void)
    {
        let http = response as? HTTPURLResponse
        let stream: NetworkDataStream? = lock.withLock {
            guard var reg = registrations[dataTask.taskIdentifier] else { return nil }
            if reg.httpDataSink != nil, let http {
                reg.cacheRange = HTTPAudioDataRange(response: http)
                registrations[dataTask.taskIdentifier] = reg
            }
            return reg.stream
        }
        stream?.didReceive(response: http)
        completionHandler(.allow)
    }
}
