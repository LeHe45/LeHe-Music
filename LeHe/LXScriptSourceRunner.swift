import Foundation
import JavaScriptCore

@objc protocol BeansLXScriptBufferExports: JSExport {
    func from(_ text: String, _ encoding: String) -> NSDictionary
    func bufToString(_ buffer: JSValue?, _ encoding: String) -> String
}

@objc protocol BeansLXScriptUtilsExports: JSExport {
    var buffer: BeansLXScriptBufferBridge { get }
    var crypto: BeansLXScriptCryptoBridge { get }
}

@objc protocol BeansLXScriptCryptoExports: JSExport {
    func md5(_ value: String) -> String
    func aesEncrypt(_ data: String, _ mode: String, _ key: String, _ iv: String) -> NSDictionary
}

@objc protocol BeansLXScriptBridgeExports: JSExport {
    func request(_ url: String, _ options: JSValue?, _ callback: JSValue?)
    func on(_ event: String, _ handler: JSValue)
    func send(_ event: String, _ payload: JSValue?)
    var EVENT_NAMES: NSDictionary { get }
    var env: NSDictionary { get }
    var utils: BeansLXScriptUtilsBridge { get }
    var version: String { get }
    var currentScriptInfo: NSDictionary { get }
}

@objc protocol BeansLXScriptDoneExports: JSExport {
    func resolve(_ value: JSValue?)
    func reject(_ value: JSValue?)
}

final class BeansLXScriptBufferBridge: NSObject, BeansLXScriptBufferExports {
    func from(_ text: String, _ encoding: String) -> NSDictionary {
        Self.dictionary(for: data(from: text, encoding: encoding))
    }

    func bufToString(_ buffer: JSValue?, _ encoding: String) -> String {
        guard let data = data(from: buffer) else {
            return buffer?.toString() ?? ""
        }
        switch encoding.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "base64":
            return data.base64EncodedString()
        case "hex":
            return data.map { String(format: "%02x", $0) }.joined()
        case "utf-8", "utf8":
            return String(data: data, encoding: .utf8) ?? ""
        default:
            return String(data: data, encoding: .utf8) ?? ""
        }
    }

    static func dictionary(for data: Data) -> NSDictionary {
        [
            "__beansBuffer": true,
            "base64": data.base64EncodedString(),
            "hex": data.map { String(format: "%02x", $0) }.joined(),
            "text": String(data: data, encoding: .utf8) ?? ""
        ]
    }

    private func data(from text: String, encoding: String) -> Data {
        switch encoding.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "base64":
            return Data(base64Encoded: text, options: [.ignoreUnknownCharacters]) ?? Data()
        case "hex":
            var value = text
                .replacingOccurrences(of: "0x", with: "")
                .replacingOccurrences(of: " ", with: "")
                .replacingOccurrences(of: "\n", with: "")
                .replacingOccurrences(of: "\r", with: "")
            if !value.count.isMultiple(of: 2) {
                value = "0" + value
            }
            var result = Data()
            var index = value.startIndex
            while index < value.endIndex {
                let next = value.index(index, offsetBy: 2)
                if let byte = UInt8(value[index..<next], radix: 16) {
                    result.append(byte)
                }
                index = next
            }
            return result
        default:
            return Data(text.utf8)
        }
    }

    private func data(from buffer: JSValue?) -> Data? {
        guard let object = buffer?.toObject() else { return nil }
        let dictionary: [String: Any]
        if let value = object as? [String: Any] {
            dictionary = value
        } else if let value = object as? NSDictionary {
            dictionary = value.reduce(into: [String: Any]()) { result, pair in
                if let key = pair.key as? String {
                    result[key] = pair.value
                }
            }
        } else if let text = object as? String {
            return Data(text.utf8)
        } else {
            return nil
        }

        if let base64 = dictionary["base64"] as? String,
           let data = Data(base64Encoded: base64, options: [.ignoreUnknownCharacters]) {
            return data
        }
        if let hex = dictionary["hex"] as? String {
            return data(from: hex, encoding: "hex")
        }
        if let text = dictionary["text"] as? String {
            return Data(text.utf8)
        }
        return nil
    }
}

final class BeansLXScriptUtilsBridge: NSObject, BeansLXScriptUtilsExports {
    let buffer = BeansLXScriptBufferBridge()
    let crypto = BeansLXScriptCryptoBridge()
}

final class BeansLXScriptCryptoBridge: NSObject, BeansLXScriptCryptoExports {
    func md5(_ value: String) -> String {
        Data(value.utf8).md5Hex()
    }

    func aesEncrypt(_ data: String, _ mode: String, _ key: String, _ iv: String) -> NSDictionary {
        let input = Data(data.utf8)
        let keyData = normalize(Data(key.utf8))
        let ivData = normalize(Data(iv.utf8))
        let usesECB = mode.lowercased().contains("ecb")
        let options = usesECB
            ? CCOptions(kCCOptionPKCS7Padding | kCCOptionECBMode)
            : CCOptions(kCCOptionPKCS7Padding)

        var output = [UInt8](repeating: 0, count: input.count + kCCBlockSizeAES128)
        var outputLength: size_t = 0
        let status = keyData.withUnsafeBytes { keyBytes in
            ivData.withUnsafeBytes { ivBytes in
                input.withUnsafeBytes { inputBytes in
                    CCCrypt(
                        CCOperation(kCCEncrypt),
                        CCAlgorithm(kCCAlgorithmAES),
                        options,
                        keyBytes.baseAddress,
                        keyData.count,
                        usesECB ? nil : ivBytes.baseAddress,
                        inputBytes.baseAddress,
                        input.count,
                        &output,
                        output.count,
                        &outputLength
                    )
                }
            }
        }
        guard status == kCCSuccess else {
            return BeansLXScriptBufferBridge.dictionary(for: Data())
        }
        return BeansLXScriptBufferBridge.dictionary(for: Data(output.prefix(outputLength)))
    }

    private func normalize(_ data: Data) -> Data {
        if data.count == kCCKeySizeAES128 {
            return data
        }
        if data.count > kCCKeySizeAES128 {
            return data.prefix(kCCKeySizeAES128)
        }
        return data + Data(repeating: 0, count: kCCKeySizeAES128 - data.count)
    }
}

final class BeansLXScriptDoneBridge: NSObject, BeansLXScriptDoneExports {
    var onResolve: ((Any?) -> Void)?
    var onReject: ((String) -> Void)?
    private var finished = false

    func resolve(_ value: JSValue?) {
        guard !finished else { return }
        finished = true
        onResolve?(value?.toObject())
    }

    func reject(_ value: JSValue?) {
        guard !finished else { return }
        finished = true
        onReject?(value?.toString() ?? "Script rejected")
    }
}

final class BeansLXScriptBridge: NSObject, BeansLXScriptBridgeExports {
    private let runtimeQueue: DispatchQueue
    private let session: URLSession
    weak var runtime: BeansLXScriptRuntime?

    let EVENT_NAMES: NSDictionary = [
        "request": "request",
        "inited": "inited",
        "updateAlert": "updateAlert"
    ]

    let env: NSDictionary = [
        "platform": "ios",
        "os": "iOS",
        "device": "iPhone",
        "isMobile": true
    ]

    let utils = BeansLXScriptUtilsBridge()
    let version: String
    let currentScriptInfo: NSDictionary

    init(runtimeQueue: DispatchQueue, source: ThirdPartySource, script: String) {
        self.runtimeQueue = runtimeQueue
        // lx.version 是 LX 自定义源 API 的版本号（当前为 2.0.0），不是 App 版本号。
        // 脚本据此判断宿主支持哪些 API；返回 App 版本号（如 1.8.1）会让脚本误判 API 很旧。
        self.version = "2.0.0"
        self.currentScriptInfo = [
            "name": source.name,
            "version": source.headers["version"] ?? "",
            "rawScript": script
        ]
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 12
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: config)
    }

    func request(_ url: String, _ options: JSValue?, _ callback: JSValue?) {
        guard let callback else { return }
        let requestOptions = dictionary(from: options?.toObject())
        guard let requestURL = URL(string: url) else {
            runtimeQueue.async {
                // LX 回调是三参 (err, resp, body)，第三个 body 缺省时传 null。
                callback.call(withArguments: [[ "message": "Invalid URL" ], NSNull(), NSNull()])
            }
            return
        }

        var request = URLRequest(url: requestURL)
        request.httpMethod = (requestOptions["method"] as? String)?.uppercased() ?? "GET"
        if let timeout = requestOptions["timeout"] as? NSNumber {
            request.timeoutInterval = timeout.doubleValue / 1000.0 > 0 ? timeout.doubleValue / 1000.0 : request.timeoutInterval
        } else if let timeout = requestOptions["timeout"] as? Double {
            request.timeoutInterval = timeout > 0 ? timeout / 1000.0 : request.timeoutInterval
        }

        let headers = dictionary(from: requestOptions["headers"])
        if !headers.isEmpty {
            for (key, value) in headers {
                request.setValue(String(describing: value), forHTTPHeaderField: key)
            }
        }
        if request.value(forHTTPHeaderField: "User-Agent") == nil {
            request.setValue("lx-music", forHTTPHeaderField: "User-Agent")
        }
        if let body = requestOptions["body"] {
            if let bodyData = body as? Data {
                request.httpBody = bodyData
            } else if let string = body as? String {
                request.httpBody = string.data(using: .utf8)
            } else {
                let dict = dictionary(from: body)
                if dict["__beansBuffer"] as? Bool == true,
                   let base64 = dict["base64"] as? String {
                    request.httpBody = Data(base64Encoded: base64, options: [.ignoreUnknownCharacters])
                } else if JSONSerialization.isValidJSONObject(dict),
                          let data = try? JSONSerialization.data(withJSONObject: dict) {
                    request.httpBody = data
                    if request.value(forHTTPHeaderField: "Content-Type") == nil {
                        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    }
                }
            }
        }
        // LX 规范还支持 form / formData：按 application/x-www-form-urlencoded 发送。
        // 只有 body 缺席时才用（body 优先，与 needle 的行为一致）。
        if request.httpBody == nil {
            let formDict: [String: Any]?
            if let form = requestOptions["form"] {
                formDict = dictionary(from: form)
            } else if let formData = requestOptions["formData"] {
                formDict = dictionary(from: formData)
            } else {
                formDict = nil
            }
            if let formDict, !formDict.isEmpty {
                request.httpBody = Self.formURLEncoded(formDict).data(using: .utf8)
                if request.value(forHTTPHeaderField: "Content-Type") == nil {
                    request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
                }
            }
        }

        session.dataTask(with: request) { [weak self] data, response, error in
            guard let self else { return }
            self.runtimeQueue.async {
                if let error {
                    callback.call(withArguments: [[ "message": error.localizedDescription ], NSNull(), NSNull()])
                    return
                }
                guard let http = response as? HTTPURLResponse else {
                    callback.call(withArguments: [[ "message": "No HTTP response" ], NSNull(), NSNull()])
                    return
                }
                let parsed = self.parseBody(data)
                let responseType = requestOptions["responseType"] as? String
                // LX Music returns `body` as the raw response string by default;
                // scripts do JSON.parse(response.body) themselves. Returning a
                // pre-parsed object breaks that (JSON.parse("[object Object]")).
                // Only return a parsed object when responseType is explicitly "json".
                let body: Any
                if responseType?.lowercased() == "json" {
                    body = parsed.value
                } else {
                    body = parsed.text
                }
                let headers = http.allHeaderFields.reduce(into: [String: String]()) { result, pair in
                    result[String(describing: pair.key)] = String(describing: pair.value)
                }
                let responseObject: [String: Any] = [
                    "statusCode": http.statusCode,
                    "headers": headers,
                    "body": body,
                    "bodyText": parsed.text,
                    "ok": (200..<300).contains(http.statusCode)
                ]
                if http.statusCode >= 400 {
                    callback.call(withArguments: [[ "message": "HTTP \(http.statusCode)" ], responseObject, body])
                } else {
                    callback.call(withArguments: [NSNull(), responseObject, body])
                }
            }
        }.resume()
    }

    /// 把字典编码为 application/x-www-form-urlencoded（key=value&key2=value2）。
    private static func formURLEncoded(_ dict: [String: Any]) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return dict.keys.sorted().map { key in
            let value = String(describing: dict[key] ?? "")
            let encodedKey = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let encodedValue = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            return "\(encodedKey)=\(encodedValue)"
        }.joined(separator: "&")
    }

    func on(_ event: String, _ handler: JSValue) {
        runtime?.register(handler: handler, for: event)
    }

    func send(_ event: String, _ payload: JSValue?) {
        runtime?.receive(event: event, payload: payload?.toObject())
    }

    private func parseBody(_ data: Data?) -> (value: Any, text: String) {
        guard let data else { return (NSNull(), "") }
        let text = String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .utf16)
            ?? data.base64EncodedString()
        if let json = try? JSONSerialization.jsonObject(with: data) {
            return (json, text)
        }
        return (text, text)
    }

    private func dictionary(from raw: Any?) -> [String: Any] {
        if let value = raw as? [String: Any] {
            return value
        }
        if let value = raw as? NSDictionary {
            return value.reduce(into: [String: Any]()) { result, pair in
                if let key = pair.key as? String {
                    result[key] = pair.value
                }
            }
        }
        return [:]
    }
}

@objc protocol BeansLXScriptTimerExports: JSExport {
    func schedule(_ delay: Double, _ callback: JSValue) -> Double
    func scheduleRepeating(_ delay: Double, _ callback: JSValue) -> Double
    func cancel(_ id: Double)
}

final class BeansLXScriptTimerBridge: NSObject, BeansLXScriptTimerExports {
    private let queue: DispatchQueue
    private let lock = NSLock()
    private var nextID: Double = 1
    private var workItems: [Double: DispatchWorkItem] = [:]
    private var repeatingTimers: [Double: DispatchSourceTimer] = [:]

    init(queue: DispatchQueue) {
        self.queue = queue
    }

    deinit {
        lock.lock()
        let items = Array(workItems.values)
        let timers = Array(repeatingTimers.values)
        workItems.removeAll()
        repeatingTimers.removeAll()
        lock.unlock()
        for item in items {
            item.cancel()
        }
        for timer in timers {
            timer.cancel()
        }
    }

    func schedule(_ delay: Double, _ callback: JSValue) -> Double {
        lock.lock()
        let id = nextID
        nextID += 1
        lock.unlock()
        let workItem = DispatchWorkItem { [weak self] in
            self?.removeWorkItem(id)
            callback.call(withArguments: [])
        }
        lock.lock()
        workItems[id] = workItem
        lock.unlock()
        queue.asyncAfter(deadline: .now() + max(0, delay) / 1000.0, execute: workItem)
        return id
    }

    func scheduleRepeating(_ delay: Double, _ callback: JSValue) -> Double {
        lock.lock()
        let id = nextID
        nextID += 1
        lock.unlock()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        let interval = max(0, delay) / 1000.0
        timer.schedule(deadline: .now() + interval, repeating: interval)
        timer.setEventHandler {
            callback.call(withArguments: [])
        }
        lock.lock()
        repeatingTimers[id] = timer
        lock.unlock()
        timer.resume()
        return id
    }

    func cancel(_ id: Double) {
        lock.lock()
        let workItem = workItems.removeValue(forKey: id)
        let timer = repeatingTimers.removeValue(forKey: id)
        lock.unlock()
        workItem?.cancel()
        timer?.cancel()
    }

    private func removeWorkItem(_ id: Double) {
        lock.lock()
        workItems.removeValue(forKey: id)
        lock.unlock()
    }
}

final class BeansLXScriptRuntime {
    private let sourceID: String
    private let queue = DispatchQueue(label: "Beans.LXScriptRuntime")
    private let context: JSContext
    private let bridge: BeansLXScriptBridge
    private let timerBridge: BeansLXScriptTimerBridge
    private var handlers: [String: JSValue] = [:]
    /// 脚本加载时通过 lx.send("inited", { status, sources }) 上报的可用平台与音质
    ///（provider code -> 音质原始字符串），nil 表示脚本未上报。只在 runtime 自己的
    ///串行队列上读写（receive 在脚本求值时触发，读取走 queue.sync）。
    private var declaredMusicSources: [String: [String]]?

    init?(source: ThirdPartySource, script: String) {
        sourceID = source.id
        guard let context = JSContext() else { return nil }
        self.context = context
        self.bridge = BeansLXScriptBridge(runtimeQueue: queue, source: source, script: script)
        self.timerBridge = BeansLXScriptTimerBridge(queue: queue)
        self.bridge.runtime = self

        context.exceptionHandler = { _, exception in
            if let exception {
                BeansLogger.shared.log("第三方脚本执行异常：\(exception)", level: .debug)
            }
        }

        context.setObject(bridge, forKeyedSubscript: "lx" as NSString)
        context.setObject(timerBridge, forKeyedSubscript: "__beansTimers" as NSString)
        var initialized = false
        queue.sync {
            context.evaluateScript("if (typeof globalThis === 'undefined') { var globalThis = this; }")
            context.evaluateScript("if (typeof global === 'undefined') { globalThis.global = globalThis; }")
            context.evaluateScript("if (typeof self === 'undefined') { globalThis.self = globalThis; }")
            context.evaluateScript("if (typeof globalThis.lx === 'undefined') { globalThis.lx = lx; }")
            context.evaluateScript("if (typeof console === 'undefined') { globalThis.console = { log: function() {}, info: function() {}, debug: function() {}, warn: function() {}, error: function() {} }; }")
            context.evaluateScript("if (typeof module === 'undefined') { var module = { exports: {} }; var exports = module.exports; }")
            context.evaluateScript("""
            (function() {
                var nativeLX = globalThis.lx || lx;
                var beansEnv = {
                    platform: nativeLX.env && nativeLX.env.platform ? nativeLX.env.platform : 'ios',
                    os: nativeLX.env && nativeLX.env.os ? nativeLX.env.os : 'iOS',
                    device: nativeLX.env && nativeLX.env.device ? nativeLX.env.device : 'iPhone',
                    isMobile: true
                };
                beansEnv.toString = function() {
                    return String(this.platform || 'ios');
                };
                globalThis.lx = {
                    EVENT_NAMES: nativeLX.EVENT_NAMES,
                    env: beansEnv,
                    utils: nativeLX.utils,
                    version: nativeLX.version,
                    currentScriptInfo: nativeLX.currentScriptInfo,
                    on: function(event, handler) {
                        return nativeLX.on(event, handler);
                    },
                    send: function(event, payload) {
                        return nativeLX.send(event, payload);
                    },
                    request: function(url, options, callback) {
                        if (typeof options === 'function') {
                            callback = options;
                            options = {};
                        }
                        if (typeof callback === 'function') {
                            return nativeLX.request(url, options || {}, callback);
                        }
                        return new Promise(function(resolve, reject) {
                            nativeLX.request(url, options || {}, function(error, response) {
                                if (error && error.message) reject(error);
                                else resolve(response);
                            });
                        });
                    }
                };
                if (typeof globalThis.fetch !== 'function') {
                    globalThis.fetch = function(url, options) {
                        return globalThis.lx.request(url, options || {}).then(function(response) {
                            var bodyText = response.bodyText || String(response.body || '');
                            var res = {
                                ok: response.ok,
                                status: response.statusCode,
                                statusCode: response.statusCode,
                                headers: response.headers,
                                text: function() {
                                    return Promise.resolve(bodyText);
                                },
                                json: function() {
                                    return Promise.resolve(
                                        typeof response.body === 'string'
                                            ? JSON.parse(response.body)
                                            : response.body
                                    );
                                },
                                arrayBuffer: function() {
                                    return Promise.resolve(Buffer.from(bodyText, 'utf8'));
                                },
                                blob: function() {
                                    return Promise.resolve({ size: bodyText.length, type: '', text: function() { return Promise.resolve(bodyText); } });
                                },
                                clone: function() { return res; }
                            };
                            return res;
                        });
                    };
                }
                if (typeof globalThis.customFetch !== 'function') {
                    globalThis.customFetch = function(url, options) {
                        return globalThis.lx.request(url, options || {}).then(function(response) {
                            if (response && typeof response.bodyText === 'string') {
                                return response.bodyText;
                            }
                            if (response && typeof response.body === 'string') {
                                return response.body;
                            }
                            return JSON.stringify(response && response.body ? response.body : {});
                        });
                    };
                }
                if (typeof globalThis.Buffer === 'undefined') {
                    var makeBeansBuffer = function(value, encoding) {
                        if (value && value.__beansBuffer) {
                            return value;
                        }
                        var text = value === null || typeof value === 'undefined'
                            ? ''
                            : String(value);
                        var buffer = nativeLX.utils.buffer.from(text, encoding || 'utf8');
                        buffer.toString = function(outputEncoding) {
                            return nativeLX.utils.buffer.bufToString(buffer, outputEncoding || 'utf8');
                        };
                        return buffer;
                    };
                    globalThis.Buffer = {
                        from: makeBeansBuffer,
                        isBuffer: function(value) {
                            return !!(value && value.__beansBuffer);
                        }
                    };
                }
                if (typeof globalThis.setTimeout !== 'function') {
                    globalThis.setTimeout = function(callback, delay) {
                        return __beansTimers.schedule(Number(delay) || 0, callback);
                    };
                    globalThis.clearTimeout = function(id) {
                        __beansTimers.cancel(Number(id) || 0);
                    };
                }
                if (typeof globalThis.setInterval !== 'function') {
                    globalThis.setInterval = function(callback, delay) {
                        return __beansTimers.scheduleRepeating(Number(delay) || 0, callback);
                    };
                    globalThis.clearInterval = globalThis.clearTimeout;
                }
                if (typeof globalThis.btoa !== 'function') {
                    globalThis.btoa = function(value) {
                        return Buffer.from(String(value), 'utf8').toString('base64');
                    };
                }
                if (typeof globalThis.atob !== 'function') {
                    globalThis.atob = function(value) {
                        return Buffer.from(String(value), 'base64').toString('utf8');
                    };
                }
                // Web APIs missing from bare JavaScriptCore that modern LX scripts use.
                if (typeof globalThis.URL === 'undefined') {
                    var BeansURL = function(url, base) {
                        var u = String(url);
                        var b = base ? String(base) : '';
                        var resolved = u;
                        if (b && u.charAt(0) === '/') {
                            var m = b.match(/^(https?:\\/\\/[^\\/]+)/i);
                            resolved = (m ? m[1] : '') + u;
                        } else if (b && u.indexOf('://') < 0) {
                            resolved = b.replace(/\\/[^\\/]*$/, '/') + u;
                        }
                        var parts = resolved.match(/^([a-zA-Z][a-zA-Z0-9+.-]*):\\/\\/([^\\/:?#]+)(?::(\\d+))?([^?#]*)(\\?[^#]*)?(#.*)?$/);
                        if (!parts) throw new Error('Invalid URL');
                        this.protocol = parts[1] + ':';
                        this.hostname = parts[2];
                        this.host = parts[2] + (parts[3] ? ':' + parts[3] : '');
                        this.port = parts[3] || '';
                        this.pathname = parts[4] || '/';
                        this.search = parts[5] || '';
                        this.hash = parts[6] || '';
                        this.href = resolved;
                        this.origin = parts[1] + '://' + this.host;
                        this.searchParams = new globalThis.URLSearchParams(this.search.replace(/^\\?/, ''));
                    };
                    BeansURL.prototype.toString = function() { return this.href; };
                    globalThis.URL = BeansURL;
                }
                if (typeof globalThis.URLSearchParams === 'undefined') {
                    var BeansURLSearchParams = function(init) {
                        this._map = {};
                        var s = '';
                        if (typeof init === 'string') s = init.replace(/^\\?/, '');
                        else if (init) { for (var k in init) { if (Object.prototype.hasOwnProperty.call(init, k)) this._map[k] = [String(init[k])]; } }
                        if (s) {
                            var pairs = s.split('&');
                            for (var i = 0; i < pairs.length; i++) {
                                var kv = pairs[i].split('=');
                                if (!kv[0]) continue;
                                var key = decodeURIComponent(kv[0].replace(/\\+/g, ' '));
                                var val = decodeURIComponent((kv[1] || '').replace(/\\+/g, ' '));
                                if (!this._map[key]) this._map[key] = [];
                                this._map[key].push(val);
                            }
                        }
                    };
                    BeansURLSearchParams.prototype.get = function(k) { var v = this._map[k]; return v ? v[0] : null; };
                    BeansURLSearchParams.prototype.getAll = function(k) { return this._map[k] ? this._map[k].slice() : []; };
                    BeansURLSearchParams.prototype.has = function(k) { return Object.prototype.hasOwnProperty.call(this._map, k); };
                    BeansURLSearchParams.prototype.set = function(k, v) { this._map[k] = [String(v)]; };
                    BeansURLSearchParams.prototype.append = function(k, v) { if (!this._map[k]) this._map[k] = []; this._map[k].push(String(v)); };
                    BeansURLSearchParams.prototype.delete = function(k) { delete this._map[k]; };
                    BeansURLSearchParams.prototype.toString = function() {
                        var out = [];
                        for (var k in this._map) { for (var i = 0; i < this._map[k].length; i++) out.push(encodeURIComponent(k) + '=' + encodeURIComponent(this._map[k][i])); }
                        return out.join('&');
                    };
                    BeansURLSearchParams.prototype.forEach = function(cb, thisArg) {
                        for (var k in this._map) { for (var i = 0; i < this._map[k].length; i++) cb.call(thisArg, this._map[k][i], k, this); }
                    };
                    globalThis.URLSearchParams = BeansURLSearchParams;
                }
                if (typeof globalThis.TextEncoder === 'undefined') {
                    var BeansTextEncoder = function() {};
                    BeansTextEncoder.prototype.encode = function(str) {
                        var s = String(str);
                        var out = [];
                        for (var i = 0; i < s.length; i++) {
                            var c = s.charCodeAt(i);
                            if (c < 0x80) out.push(c);
                            else if (c < 0x800) { out.push(0xc0 | (c >> 6)); out.push(0x80 | (c & 0x3f)); }
                            else if (c >= 0xd800 && c < 0xdc00 && i + 1 < s.length) {
                                var c2 = s.charCodeAt(i + 1);
                                if (c2 >= 0xdc00 && c2 < 0xe000) {
                                    var cp = 0x10000 + ((c - 0xd800) << 10) + (c2 - 0xdc00);
                                    out.push(0xf0 | (cp >> 18)); out.push(0x80 | ((cp >> 12) & 0x3f)); out.push(0x80 | ((cp >> 6) & 0x3f)); out.push(0x80 | (cp & 0x3f)); i++;
                                } else { out.push(0xef, 0xbf, 0xbd); }
                            } else if (c >= 0xdc00 && c < 0xe000) { out.push(0xef, 0xbf, 0xbd); }
                            else { out.push(0xe0 | (c >> 12)); out.push(0x80 | ((c >> 6) & 0x3f)); out.push(0x80 | (c & 0x3f)); }
                        }
                        return Buffer.from(out);
                    };
                    BeansTextEncoder.prototype.encodeInto = function(str, dest) {
                        var bytes = this.encode(str);
                        var n = Math.min(bytes.length, dest.length);
                        for (var i = 0; i < n; i++) dest[i] = bytes[i];
                        return { read: str.length, written: n };
                    };
                    globalThis.TextEncoder = BeansTextEncoder;
                }
                if (typeof globalThis.TextDecoder === 'undefined') {
                    var BeansTextDecoder = function() {};
                    BeansTextDecoder.prototype.decode = function(input) {
                        if (!input) return '';
                        if (typeof input === 'string') return input;
                        var buf = input;
                        if (buf.__beansBuffer && buf.base64) return Buffer.from(buf.base64, 'base64').toString('utf8');
                        if (buf.length !== undefined) {
                            var bytes = [];
                            for (var i = 0; i < buf.length; i++) bytes.push(buf[i]);
                            return Buffer.from(bytes).toString('utf8');
                        }
                        return String(input);
                    };
                    globalThis.TextDecoder = BeansTextDecoder;
                }
                if (typeof globalThis.AbortController === 'undefined') {
                    var BeansAbortController = function() {
                        this.signal = { aborted: false, onabort: null, addEventListener: function() {}, removeEventListener: function() {} };
                    };
                    BeansAbortController.prototype.abort = function() { this.signal.aborted = true; if (typeof this.signal.onabort === 'function') this.signal.onabort(); };
                    globalThis.AbortController = BeansAbortController;
                }
                if (typeof globalThis.queueMicrotask === 'undefined') {
                    globalThis.queueMicrotask = function(cb) { Promise.resolve().then(cb); };
                }
                if (typeof Promise.any !== 'function') {
                    Promise.any = function(iterable) {
                        return new Promise(function(resolve, reject) {
                            var values = Array.prototype.slice.call(iterable || []);
                            if (!values.length) {
                                reject(new Error('All promises were rejected'));
                                return;
                            }
                            var pending = values.length;
                            var errors = [];
                            values.forEach(function(value, index) {
                                Promise.resolve(value).then(resolve, function(error) {
                                    errors[index] = error;
                                    pending -= 1;
                                    if (pending === 0) {
                                        reject(new Error('All promises were rejected'));
                                    }
                                });
                            });
                        });
                    };
                }
                if (!JSON.__beansOriginalParse) {
                    JSON.__beansOriginalParse = JSON.parse;
                    JSON.parse = function(value) {
                        return value !== null && typeof value === 'object'
                            ? value
                            : JSON.__beansOriginalParse(value);
                    };
                }
            })();
            """)
            context.evaluateScript("globalThis.cerumusic = { request: function(url, options, callback) { return globalThis.lx.request(url, options, callback); }, utils: globalThis.lx.utils, env: globalThis.lx.env, version: globalThis.lx.version, currentScriptInfo: globalThis.lx.currentScriptInfo, NoticeCenter: function() {}, stopRequests: function() {} }; ")
            _ = context.evaluateScript(script)
            if context.exception == nil {
                _ = context.evaluateScript("globalThis.__beansPlugin = module.exports;")
                _ = context.evaluateScript("globalThis.__beansMusicPlugin = globalThis.MusicPlugin || {};")
                initialized = context.exception == nil
            }
        }
        if !initialized { return nil }
    }

    func register(handler: JSValue, for event: String) {
        handlers[event] = handler
    }

    func receive(event: String, payload: Any?) {
        guard event == "inited" else { return }
        let dict: [String: Any]?
        if let d = payload as? [String: Any] {
            dict = d
            if let sources = d["sources"] as? [String: Any] {
                BeansLogger.shared.log("第三方脚本初始化：\(sourceID) sources=\(sources.keys.sorted().joined(separator: ","))", level: .debug)
            }
        } else if let d = payload as? NSDictionary {
            dict = d.reduce(into: [String: Any]()) { result, pair in
                if let key = pair.key as? String { result[key] = pair.value }
            }
            if let sources = dict?["sources"] as? NSDictionary {
                let names = sources.allKeys.compactMap { $0 as? String }.sorted().joined(separator: ",")
                BeansLogger.shared.log("第三方脚本初始化：\(sourceID) sources=\(names)", level: .debug)
            }
        } else {
            dict = nil
        }
        if let dict { storeDeclaredSources(from: dict) }
    }

    /// 记录脚本上报的可用平台。status 明确为 false 时视为初始化失败，不记录可用平台。
    private func storeDeclaredSources(from dict: [String: Any]) {
        if let status = dict["status"] as? Bool, !status {
            declaredMusicSources = [:]
            return
        }
        if let status = dict["status"] as? NSNumber, !status.boolValue {
            declaredMusicSources = [:]
            return
        }
        declaredMusicSources = Self.parseDeclaredSources(dict["sources"])
    }

    /// 把 inited 的 sources 解析为 provider code -> 音质原始字符串。
    /// 每家格式为 { name, type, actions, qualitys: [...] }，兼容 quality / qualityOptions
    /// 以及值本身就是音质数组的写法；解析不出时返回空字典（不抛错）。
    private static func parseDeclaredSources(_ raw: Any?) -> [String: [String]] {
        let sourcesDict: [String: Any]?
        if let d = raw as? [String: Any] {
            sourcesDict = d
        } else if let d = raw as? NSDictionary {
            sourcesDict = d.reduce(into: [String: Any]()) { result, pair in
                if let key = pair.key as? String { result[key] = pair.value }
            }
        } else {
            return [:]
        }
        var result: [String: [String]] = [:]
        for (code, rawEntry) in sourcesDict ?? [:] {
            let entry: [String: Any]?
            if let d = rawEntry as? [String: Any] {
                entry = d
            } else if let d = rawEntry as? NSDictionary {
                entry = d.reduce(into: [String: Any]()) { result, pair in
                    if let key = pair.key as? String { result[key] = pair.value }
                }
            } else {
                entry = nil
            }
            var qualities: [String] = []
            if let entry {
                for key in ["qualitys", "quality", "qualityOptions"] {
                    if let arr = entry[key] as? [String] {
                        qualities = arr
                        break
                    }
                    if let arr = entry[key] as? NSArray {
                        qualities = arr.compactMap { $0 as? String }
                        break
                    }
                    if let str = entry[key] as? String, !str.isEmpty {
                        qualities = [str]
                        break
                    }
                }
            } else if let arr = rawEntry as? [String] {
                qualities = arr
            } else if let arr = rawEntry as? NSArray {
                qualities = arr.compactMap { $0 as? String }
            }
            result[code] = qualities
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        }
        return result
    }

    /// 脚本上报的可用平台与音质，nil 表示脚本加载时未上报 inited。
    func declaredSources() -> [String: [String]]? {
        queue.sync { declaredMusicSources }
    }

    /// 脚本是否提供音乐地址解析入口（注册了 request 处理，或导出了 musicUrl / getMusicUrl）。
    func hasMusicURLResolver() -> Bool {
        queue.sync {
            if handlers["request"] != nil { return true }
            let kind = context.evaluateScript("""
            (function() {
                if (typeof __beansPlugin !== 'undefined' && typeof __beansPlugin.musicUrl === 'function') { return 'musicUrl'; }
                if (typeof __beansMusicPlugin !== 'undefined' && typeof __beansMusicPlugin.getMusicUrl === 'function') { return 'musicPluginGetMusicUrl'; }
                if (typeof __beansPlugin !== 'undefined' && typeof __beansPlugin.getMusicUrl === 'function') { return 'pluginGetMusicUrl'; }
                return '';
            })()
            """)?.toString() ?? ""
            return !kind.isEmpty
        }
    }

    func invokeRequest(payload: [String: Any], timeout: TimeInterval = 25) -> Any? {
        invokeRequestDetailed(payload: payload, timeout: timeout).value
    }

    /// 带失败原因的调用：value 为脚本返回的解析结果，errorMessage 为脚本 reject 时的
    /// 报错原文（调用超时则为 nil）。探活检测用它来写明每个平台死在哪。
    func invokeRequestDetailed(payload: [String: Any], timeout: TimeInterval = 25) -> (value: Any?, errorMessage: String?) {
        let semaphore = DispatchSemaphore(value: 0)
        var result: Any?
        var failureMessage: String?
        let resultLock = NSLock()
        let done = BeansLXScriptDoneBridge()
        let rejectSourceID = sourceID
        done.onResolve = { value in
            resultLock.lock()
            result = value
            resultLock.unlock()
            semaphore.signal()
        }
        done.onReject = { message in
            resultLock.lock()
            failureMessage = message
            resultLock.unlock()
            BeansLogger.shared.log("第三方脚本解析失败：\(rejectSourceID) \(message)", level: .error)
            semaphore.signal()
        }

        queue.async {
            let handler = self.handlers["request"]
            let resolverKind = self.context.evaluateScript("""
            (function() {
                if (typeof __beansPlugin !== 'undefined' && typeof __beansPlugin.musicUrl === 'function') {
                    return 'musicUrl';
                }
                if (typeof __beansMusicPlugin !== 'undefined' && typeof __beansMusicPlugin.getMusicUrl === 'function') {
                    return 'musicPluginGetMusicUrl';
                }
                if (typeof __beansPlugin !== 'undefined' && typeof __beansPlugin.getMusicUrl === 'function') {
                    return 'pluginGetMusicUrl';
                }
                return '';
            })()
            """)?.toString() ?? ""
            guard handler != nil || !resolverKind.isEmpty else {
                BeansLogger.shared.log("第三方脚本没有可用的音乐地址解析入口：\(self.sourceID)", level: .error)
                semaphore.signal()
                return
            }
            if let handler {
                self.context.setObject(handler, forKeyedSubscript: "__beansHandler" as NSString)
            }
            self.context.setObject(payload as NSDictionary, forKeyedSubscript: "__beansPayload" as NSString)
            self.context.setObject(done, forKeyedSubscript: "__beansDone" as NSString)
            let invocation: String
            if handler != nil {
                invocation = "__beansHandler(__beansPayload)"
            } else {
                switch resolverKind {
                case "musicPluginGetMusicUrl":
                    invocation = "__beansMusicPlugin.getMusicUrl(__beansPayload.source, __beansPayload.info.musicInfo.musicId || __beansPayload.info.musicInfo.songmid || __beansPayload.info.musicInfo.id, __beansPayload.info.type)"
                case "pluginGetMusicUrl":
                    invocation = "__beansPlugin.getMusicUrl(__beansPayload.source, __beansPayload.info.musicInfo.musicId || __beansPayload.info.musicInfo.songmid || __beansPayload.info.musicInfo.id, __beansPayload.info.type)"
                default:
                    invocation = "__beansPlugin.musicUrl(__beansPayload.source, __beansPayload.info.musicInfo, __beansPayload.info.type)"
                }
            }
            _ = self.context.evaluateScript("""
            (function() {
                try {
                    Promise.resolve(
                        \(invocation)
                    ).then(
                        function(value) { __beansDone.resolve(value); },
                        function(error) { __beansDone.reject(error && error.message ? error.message : String(error)); }
                    );
                } catch (error) {
                    __beansDone.reject(error && error.message ? error.message : String(error));
                }
            })();
            """)
            if self.context.exception != nil {
                BeansLogger.shared.log("第三方脚本调用异常：\(self.sourceID)", level: .error)
                semaphore.signal()
            }
        }

        let deadline = DispatchTime.now() + timeout
        if semaphore.wait(timeout: deadline) == .timedOut {
            BeansLogger.shared.log("第三方脚本调用超时：\(sourceID) \(Int(timeout))s", level: .error)
        }
        resultLock.lock()
        let finalResult = result
        let finalError = failureMessage
        resultLock.unlock()
        return (finalResult, finalError)
    }
}

/// 脚本音源可用性检测结果。
/// 第一层（声明）：脚本是否加载成功并上报了可用平台/解析入口（不发网络请求）。
/// 第二层（存活）：liveSources/deadReasons，nil 表示尚未做存活检测；落地后 available
/// 以真实后端为准（至少一个平台返回可播放地址才算可用）。
struct ScriptSourceProbe: Sendable {
    var available: Bool
    /// 脚本上报的可用平台：provider code -> 音质原始字符串（脚本声明的原值）。
    var musicSources: [String: [String]]
    /// 返回过可播放地址的平台（provider code），nil = 尚未做存活检测。
    var liveSources: [String]? = nil
    /// 未返回地址的平台 -> 失败原因短语，nil = 尚未做存活检测。
    var deadReasons: [String: String]? = nil
}

/// 检测 continuation 的一次性恢复盒：求值块与超时块在不同队列上跑，
/// 谁先到谁恢复，另一方直接丢弃；后台求值即使超时仍可完成并写入缓存。
private final class ProbeResumeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var resumed = false
    private let continuation: CheckedContinuation<ScriptSourceProbe, Never>

    init(_ continuation: CheckedContinuation<ScriptSourceProbe, Never>) {
        self.continuation = continuation
    }

    func resumeOnce(_ value: ScriptSourceProbe) {
        lock.lock()
        defer { lock.unlock() }
        guard !resumed else { return }
        resumed = true
        continuation.resume(returning: value)
    }
}

final class LXScriptSourceRunner {
    static let shared = LXScriptSourceRunner()

    private let runtimeQueue = DispatchQueue(label: "Beans.LXScriptSourceRunner")
    private var cache: [String: BeansLXScriptRuntime] = [:]
    /// 检测结果缓存（key 与运行时缓存一致：source id + 脚本 hash，脚本改了自动失效）。
    private var probeCache: [String: ScriptSourceProbe] = [:]

    /// 检测一个脚本音源是否可用：加载脚本（走运行时缓存，不重复求值），读取脚本上报的
    /// musicSources，并确认脚本提供了音乐地址解析入口。全程在后台队列执行，10 秒超时
    /// 计为不可用，绝不阻塞主线程；超时后后台求值仍可完成并写入缓存。
    func probe(source: ThirdPartySource, force: Bool = false) async -> ScriptSourceProbe {
        guard let script = source.script, !script.isEmpty else {
            return ScriptSourceProbe(available: false, musicSources: [:])
        }
        let key = "\(source.id)|\(script.hashValue)"
        return await withCheckedContinuation { continuation in
            let box = ProbeResumeBox(continuation)
            self.runtimeQueue.async {
                if !force, let cached = self.probeCache[key] {
                    box.resumeOnce(cached)
                    return
                }
                let result = self.fastProbe(source: source, script: script)
                self.probeCache[key] = result
                box.resumeOnce(result)
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 10) {
                box.resumeOnce(ScriptSourceProbe(available: false, musicSources: [:]))
            }
        }
    }

    /// 第一层（声明）检测：加载脚本（走运行时缓存），读脚本上报的 musicSources 与
    /// 解析入口。不发任何网络请求，所以很快；存活检测在 probeLiveness 里另外做。
    private func fastProbe(source: ThirdPartySource, script: String) -> ScriptSourceProbe {
        if let runtime = runtime(for: source, script: script) {
            let sources = runtime.declaredSources() ?? [:]
            let hasResolver = runtime.hasMusicURLResolver()
            return ScriptSourceProbe(available: !sources.isEmpty || hasResolver, musicSources: sources)
        }
        return ScriptSourceProbe(available: false, musicSources: [:])
    }

    /// 后端存活检测（第二层）：对脚本声明的每个平台各做一次 musicUrl 解析（固定测试曲
    /// 周杰伦《晴天》：网易 186016、QQ songmid 0039MnYb0qxYhV、酷狗 hash
    /// b3a52a7a958bf0aed0ebfba2e9a818b7，JOOX 复用 QQ songmid），并行跑、每平台
    /// 20 秒上限；只判断后端是否返回可播放地址，不下载音频。结果合并进检测缓存，
    /// 只有脚本改了（source id + 脚本哈希变了）才重新检测。只在后台跑，不阻塞列表显示。
    func probeLiveness(source: ThirdPartySource) async -> ScriptSourceProbe {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: self.probeLivenessSync(source: source))
            }
        }
    }

    private func probeLivenessSync(source: ThirdPartySource) -> ScriptSourceProbe {
        guard let script = source.script, !script.isEmpty else {
            return ScriptSourceProbe(available: false, musicSources: [:])
        }
        let key = "\(source.id)|\(script.hashValue)"
        // 第一层结果与运行时都在 runner 的串行队列上取，避免缓存竞态。
        let (base, scriptRuntime): (ScriptSourceProbe, BeansLXScriptRuntime?) = runtimeQueue.sync {
            let cached = probeCache[key]
            let base = cached ?? fastProbe(source: source, script: script)
            if cached == nil { probeCache[key] = base }
            return (base, runtime(for: source, script: script))
        }
        // 已有存活结果就不重复测（强制重测时第一层已把缓存刷成只有声明的结果）。
        if base.liveSources != nil { return base }
        guard base.available, !base.musicSources.isEmpty, let scriptRuntime else { return base }
        let codes = base.musicSources.keys.sorted()
        let group = DispatchGroup()
        var live: [String] = []
        var dead: [String: String] = [:]
        let lock = NSLock()
        for code in codes {
            group.enter()
            DispatchQueue.global(qos: .utility).async {
                let (isLive, reason) = self.probeOnePlatform(runtime: scriptRuntime, providerCode: code)
                lock.lock()
                if isLive {
                    live.append(code)
                } else if let reason {
                    dead[code] = reason
                }
                lock.unlock()
                group.leave()
            }
        }
        group.wait()
        var merged = base
        merged.liveSources = live.sorted()
        merged.deadReasons = dead
        // 存活检测落地后，可用性以真实后端为准：至少一个平台返回地址才算可用。
        merged.available = !live.isEmpty
        runtimeQueue.sync { probeCache[key] = merged }
        return merged
    }

    /// 对一个平台做一次 musicUrl 解析（探活）。返回（是否拿到可播放地址，失败原因短语）。
    private func probeOnePlatform(runtime: BeansLXScriptRuntime, providerCode: String) -> (live: Bool, reason: String?) {
        let payload: [String: Any] = [
            "action": "musicUrl",
            "source": providerCode,
            "info": [
                "type": "320k",
                "musicInfo": Self.probeTestMusicInfo(providerCode: providerCode)
            ]
        ]
        let (value, error) = runtime.invokeRequestDetailed(payload: payload, timeout: 20)
        if let urlString = value.flatMap({ extractURLString(from: $0) }),
           let url = URL(string: urlString),
           let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
            return (true, nil)
        }
        return (false, Self.shortProbeReason(from: error))
    }

    /// 探活测试曲：周杰伦《晴天》，三家都有真实 ID（网易 186016、QQ songmid
    /// 0039MnYb0qxYhV、酷狗 hash b3a52a7a958bf0aed0ebfba2e9a818b7；JOOX 复用 QQ
    /// songmid）。只做一次 musicUrl 解析、不下载音频；后端返回地址即视为存活。
    private static func probeTestMusicInfo(providerCode: String) -> [String: Any] {
        [
            "id": "186016",
            "songId": "186016",
            "musicId": "186016",
            "musicrid": "186016",
            "mid": "0039MnYb0qxYhV",
            "songmid": "0039MnYb0qxYhV",
            "mediaId": "003Qui1q2u1Zho",
            "media_mid": "003Qui1q2u1Zho",
            "mediaMid": "003Qui1q2u1Zho",
            "strMediaMid": "003Qui1q2u1Zho",
            "copyrightId": "186016",
            "contentId": "186016",
            "hash": "b3a52a7a958bf0aed0ebfba2e9a818b7",
            "rid": "186016",
            "name": "晴天",
            "songName": "晴天",
            "singer": "周杰伦",
            "artist": "周杰伦",
            "artists": ["周杰伦"],
            "source": providerCode,
            "album": "叶惠美",
            "albumName": "叶惠美",
            "albumId": "966846",
            "albumAudioId": "32100650",
            "interval": "",
            "_types": [String: Any](),
            "meta": [String: Any]()
        ]
    }

    /// 把脚本探活失败的报错原文浓缩成一句短原因（界面上显示用）。
    private static func shortProbeReason(from error: String?) -> String {
        guard let error, !error.isEmpty else { return "请求超时" }
        if error.contains("接口不存在") { return "接口已失效" }
        if error.contains("授权") { return "授权被拒" }
        if error.contains("超时") { return "请求超时" }
        if error.contains("令牌") || error.contains("fetch failed") || error.contains("无法连接") || error.contains("网络") {
            return "无法连接"
        }
        if error.contains("不支持音质") { return "不支持该音质" }
        if error.contains("无数据") { return "后端无数据" }
        return "解析失败"
    }

    func resolve(
        source: ThirdPartySource,
        script: String,
        songSource: SongSource,
        songID: String,
        qqMid: String? = nil,
        qqMediaMid: String? = nil,
        kugouID: String? = nil,
        name: String,
        artists: String,
        quality: String,
        excludedHosts: Set<String>
    ) async -> UnblockService.Resolved? {
        await withCheckedContinuation { continuation in
            runtimeQueue.async {
                continuation.resume(returning: self.resolveSync(
                    source: source,
                    script: script,
                    songSource: songSource,
                    songID: songID,
                    qqMid: qqMid,
                    qqMediaMid: qqMediaMid,
                    kugouID: kugouID,
                    name: name,
                    artists: artists,
                    quality: quality,
                    excludedHosts: excludedHosts
                ))
            }
        }
    }

    private func resolveSync(
        source: ThirdPartySource,
        script: String,
        songSource: SongSource,
        songID: String,
        qqMid: String?,
        qqMediaMid: String?,
        kugouID: String?,
        name: String,
        artists: String,
        quality: String,
        excludedHosts: Set<String>
    ) -> UnblockService.Resolved? {
        let runtime = runtime(for: source, script: script)
        let payload: [String: Any] = [
            "action": "musicUrl",
            "source": providerCode(for: songSource),
            "info": [
                "type": quality,
                "musicInfo": musicInfoPayload(
                    songSource: songSource,
                    songID: songID,
                    qqMid: qqMid,
                    qqMediaMid: qqMediaMid,
                    kugouID: kugouID,
                    name: name,
                    artists: artists
                )
            ]
        ]
        guard let raw = runtime?.invokeRequest(payload: payload) else { return nil }
        guard let urlString = extractURLString(from: raw),
              let url = URL(string: urlString),
              let playable = playableURL(url, excludedHosts: excludedHosts) else {
            return nil
        }
        return UnblockService.Resolved(
            url: playable,
            source: source.name,
            quality: ThirdPartyAudioQuality(sourceValue: quality) ?? .kb320
        )
    }

    private func runtime(for source: ThirdPartySource, script: String) -> BeansLXScriptRuntime? {
        let key = "\(source.id)|\(script.hashValue)"
        if let cached = cache[key] { return cached }
        guard let runtime = BeansLXScriptRuntime(source: source, script: script) else { return nil }
        cache[key] = runtime
        return runtime
    }

    private func musicInfoPayload(
        songSource: SongSource,
        songID: String,
        qqMid: String?,
        qqMediaMid: String?,
        kugouID: String?,
        name: String,
        artists: String
    ) -> [String: Any] {
        let qqSongMid = qqMid?.trimmingCharacters(in: .whitespacesAndNewlines)
        let qqSongMediaMid = qqMediaMid?.trimmingCharacters(in: .whitespacesAndNewlines)
        let primaryID = (songSource == .qq ? qqSongMid : nil) ?? songID
        let resolvedHash = (songSource == .kugou ? kugouID : nil) ?? songID
        let artistList = artists
            .split(whereSeparator: { $0 == "/" || $0 == "&" || $0 == "," })
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        var payload: [String: Any] = [
            "id": songID,
            "songId": songID,
            "musicId": primaryID,
            "musicrid": songID,
            "mid": qqSongMid ?? primaryID,
            "songmid": qqSongMid ?? primaryID,
            "mediaId": qqSongMediaMid ?? primaryID,
            "media_mid": qqSongMediaMid ?? primaryID,
            "mediaMid": qqSongMediaMid ?? primaryID,
            "strMediaMid": qqSongMediaMid ?? primaryID,
            "copyrightId": songID,
            "contentId": songID,
            "hash": resolvedHash,
            "rid": songID,
            "name": name,
            "songName": name,
            "singer": artists,
            "artist": artists,
            "artists": artistList,
            "source": providerCode(for: songSource),
            "album": "",
            "albumName": "",
            "albumId": "",
            "albumAudioId": "",
            "interval": "",
            "_types": [String: Any](),
            "meta": [String: Any]()
        ]
        return payload
    }

    private func providerCode(for source: SongSource) -> String {
        switch source {
        case .netease: return "wy"
        case .qq: return "tx"
        case .kugou: return "kg"
        case .soda: return "qs"
        }
    }

    private func extractURLString(from raw: Any) -> String? {
        if let string = raw as? String {
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") {
                return trimmed
            }
            if trimmed.hasPrefix("//") {
                return "https:" + trimmed
            }
            if (trimmed.hasPrefix("{") || trimmed.hasPrefix("[")),
               let data = trimmed.data(using: .utf8),
               let object = try? JSONSerialization.jsonObject(with: data) {
                return extractURLString(from: object)
            }
            return nil
        }
        if let array = raw as? [Any] {
            for item in array {
                if let url = extractURLString(from: item) {
                    return url
                }
            }
            return nil
        }
        if let nsArray = raw as? NSArray {
            for item in nsArray {
                if let url = extractURLString(from: item) {
                    return url
                }
            }
            return nil
        }
        if let dict = raw as? [String: Any] {
            let paths = [
                "musicUrl",
                "musicurl",
                "music",
                "url",
                "play_url",
                "playUrl",
                "src",
                "audioUrl",
                "audio_url",
                "link",
                "purl",
                "data.url",
                "data.musicUrl",
                "data.musicurl",
                "data.music",
                "data.play_url",
                "data.playUrl",
                "data.src",
                "data.audioUrl",
                "data.audio_url",
                "data.link",
                "result.url",
                "result.musicUrl",
                "result.musicurl",
                "result.music",
                "result.play_url",
                "result.playUrl",
                "result.src",
                "result.audioUrl",
                "result.link"
            ]
            for path in paths {
                if let value = valueAtPath(dict, path),
                   let url = extractURLString(from: value) {
                    return url
                }
            }
            // Some sources return a wrapper with a provider-specific key.
            // Recurse only through likely payload containers to avoid picking a cover URL.
            for key in ["data", "result", "response", "body", "payload", "musicInfo"] {
                if let value = dict[key],
                   let url = extractURLString(from: value) {
                    return url
                }
            }
        }
        if let nsDict = raw as? NSDictionary {
            let dict = nsDict.reduce(into: [String: Any]()) { result, pair in
                if let key = pair.key as? String {
                    result[key] = pair.value
                }
            }
            return extractURLString(from: dict)
        }
        return nil
    }

    private func valueAtPath(_ obj: Any, _ path: String) -> Any? {
        var current: Any = obj
        for key in path.split(separator: ".") {
            if let dict = current as? [String: Any], let next = dict[String(key)] {
                current = next
            } else if let dict = current as? NSDictionary, let next = dict[String(key)] {
                current = next
            } else {
                return nil
            }
        }
        return current
    }

    private func playableURL(_ url: URL, excludedHosts: Set<String>) -> URL? {
        guard let host = url.host?.lowercased(), !host.isEmpty else { return url }
        if excludedHosts.contains(host) { return nil }
        if host.contains("qq.com") || host.contains("qqmusic") || host.contains("gitv.tv") {
            return url
        }
        return url
    }
}
