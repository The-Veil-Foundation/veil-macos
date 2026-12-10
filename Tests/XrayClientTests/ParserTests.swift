import XCTest
@testable import XrayClient

final class LinkParserTests: XCTestCase {

    func testVLESSReality() throws {
        let link = "vless://11111111-2222-3333-4444-555555555555@example.com:443?encryption=none&security=reality&sni=www.microsoft.com&fp=chrome&pbk=somepublickey&sid=abcd&type=tcp&flow=xtls-rprx-vision#MyServer"
        let cfg = try LinkParser.parse(link)
        XCTAssertEqual(cfg.proto, .vless)
        XCTAssertEqual(cfg.address, "example.com")
        XCTAssertEqual(cfg.port, 443)
        XCTAssertEqual(cfg.uuid, "11111111-2222-3333-4444-555555555555")
        XCTAssertEqual(cfg.security, .reality)
        XCTAssertEqual(cfg.sni, "www.microsoft.com")
        XCTAssertEqual(cfg.fingerprint, "chrome")
        XCTAssertEqual(cfg.publicKey, "somepublickey")
        XCTAssertEqual(cfg.shortId, "abcd")
        XCTAssertEqual(cfg.flow, "xtls-rprx-vision")
        XCTAssertEqual(cfg.name, "MyServer")
    }

    func testVLESSWebSocketTLS() throws {        let link = "vless://abc@host.net:8443?encryption=none&security=tls&type=ws&path=%2Fwspath&host=cdn.host.net&sni=cdn.host.net#WS"
        let cfg = try LinkParser.parse(link)
        XCTAssertEqual(cfg.network, .ws)
        XCTAssertEqual(cfg.security, .tls)
        XCTAssertEqual(cfg.path, "/wspath")
        XCTAssertEqual(cfg.host, "cdn.host.net")
    }

    func testVLESSXHTTPPostQuantumReality() throws {
        let link = "vless://11111111-2222-3333-4444-555555555555@1.2.3.4:443?type=xhttp&encryption=mlkem768x25519plus.native.0rtt.ANXtyy6hcZrJHshgKIEe9FuUa-p-oJvtMFc6C_0njDc&path=%2Fajax%2Flibs%2Fjquery%2F3.7.1%2Fjquery.min.js&host=cdnjs.cloudflare.com&mode=stream-up&x_padding_bytes=100-1000&extra=%7B%22xPaddingBytes%22%3A%22100-1000%22%7D&security=reality&pbk=n0gvFidjvOZT4iKxqi0VJpeRVky1gFb33bc4FHV8fzc&fp=firefox&sni=mirror.yandex.ru&sid=#PQ"
        let cfg = try LinkParser.parse(link)
        XCTAssertEqual(cfg.proto, .vless)
        XCTAssertEqual(cfg.network, .xhttp)
        XCTAssertEqual(cfg.security, .reality)
        XCTAssertEqual(cfg.encryption, "mlkem768x25519plus.native.0rtt.ANXtyy6hcZrJHshgKIEe9FuUa-p-oJvtMFc6C_0njDc")
        XCTAssertEqual(cfg.path, "/ajax/libs/jquery/3.7.1/jquery.min.js")
        XCTAssertEqual(cfg.host, "cdnjs.cloudflare.com")
        XCTAssertEqual(cfg.xhttpMode, "stream-up")
        XCTAssertEqual(cfg.xPaddingBytes, "100-1000")
        XCTAssertEqual(cfg.sni, "mirror.yandex.ru")
        XCTAssertEqual(cfg.fingerprint, "firefox")
        XCTAssertEqual(cfg.publicKey, "n0gvFidjvOZT4iKxqi0VJpeRVky1gFb33bc4FHV8fzc")
    }

    func testVMessBase64() throws {
        let json = """
        {"v":"2","ps":"VMessNode","add":"1.2.3.4","port":"443","id":"aaaa-bbbb","aid":"0","net":"ws","type":"none","host":"h.com","path":"/p","tls":"tls"}
        """
        let b64 = Data(json.utf8).base64EncodedString()
        let cfg = try LinkParser.parse("vmess://\(b64)")
        XCTAssertEqual(cfg.proto, .vmess)
        XCTAssertEqual(cfg.address, "1.2.3.4")
        XCTAssertEqual(cfg.port, 443)
        XCTAssertEqual(cfg.uuid, "aaaa-bbbb")
        XCTAssertEqual(cfg.network, .ws)
        XCTAssertEqual(cfg.security, .tls)
        XCTAssertEqual(cfg.name, "VMessNode")
    }

    func testTrojanDefaultsTLS() throws {
        let cfg = try LinkParser.parse("trojan://pass123@t.example.com:443?sni=t.example.com#Trojan")
        XCTAssertEqual(cfg.proto, .trojan)
        XCTAssertEqual(cfg.password, "pass123")
        XCTAssertEqual(cfg.security, .tls)
        XCTAssertEqual(cfg.sni, "t.example.com")
    }

    func testShadowsocksSIP002() throws {
        // userinfo = base64("aes-256-gcm:secretpass")
        let userinfo = Data("aes-256-gcm:secretpass".utf8).base64EncodedString()
        let cfg = try LinkParser.parse("ss://\(userinfo)@ss.example.com:8388#SS")
        XCTAssertEqual(cfg.proto, .shadowsocks)
        XCTAssertEqual(cfg.method, "aes-256-gcm")
        XCTAssertEqual(cfg.password, "secretpass")
        XCTAssertEqual(cfg.address, "ss.example.com")
        XCTAssertEqual(cfg.port, 8388)
    }

    func testHysteria2() throws {
        let link = "hysteria2://mypassword@hy2.example.com:443?sni=bing.com&obfs=salamander&obfs-password=obfssecret&insecure=1&alpn=h3#HY2"
        let cfg = try LinkParser.parse(link)
        XCTAssertEqual(cfg.proto, .hysteria2)
        XCTAssertEqual(cfg.engine, .singbox)
        XCTAssertEqual(cfg.address, "hy2.example.com")
        XCTAssertEqual(cfg.port, 443)
        XCTAssertEqual(cfg.password, "mypassword")
        XCTAssertEqual(cfg.sni, "bing.com")
        XCTAssertEqual(cfg.obfs, "salamander")
        XCTAssertEqual(cfg.obfsPassword, "obfssecret")
        XCTAssertTrue(cfg.allowInsecure)
        XCTAssertEqual(cfg.alpn, ["h3"])
        XCTAssertEqual(cfg.name, "HY2")
    }

    func testHy2AliasScheme() throws {
        let cfg = try LinkParser.parse("hy2://pw@h.com:8443?sni=h.com#A")
        XCTAssertEqual(cfg.proto, .hysteria2)
        XCTAssertEqual(cfg.password, "pw")
    }

    func testTUIC() throws {
        let link = "tuic://11111111-2222-3333-4444-555555555555:tuicpass@tuic.example.com:443?sni=cloudflare.com&congestion_control=bbr&udp_relay_mode=native&alpn=h3#TUIC"
        let cfg = try LinkParser.parse(link)
        XCTAssertEqual(cfg.proto, .tuic)
        XCTAssertEqual(cfg.engine, .singbox)
        XCTAssertEqual(cfg.uuid, "11111111-2222-3333-4444-555555555555")
        XCTAssertEqual(cfg.password, "tuicpass")
        XCTAssertEqual(cfg.sni, "cloudflare.com")
        XCTAssertEqual(cfg.congestionControl, "bbr")
        XCTAssertEqual(cfg.udpRelayMode, "native")
    }

    func testAnyTLS() throws {
        let link = "anytls://secretpw@a.example.com:8443?sni=example.com&insecure=1&alpn=h2,http/1.1#AnyTLS"
        let cfg = try LinkParser.parse(link)
        XCTAssertEqual(cfg.proto, .anytls)
        XCTAssertEqual(cfg.engine, .singbox)
        XCTAssertEqual(cfg.password, "secretpw")
        XCTAssertEqual(cfg.sni, "example.com")
        XCTAssertTrue(cfg.allowInsecure)
        XCTAssertEqual(cfg.alpn, ["h2", "http/1.1"])
    }

    func testWireGuardURI() throws {
        let link = "wireguard://cHJpdmF0ZWtleQ@wg.example.com:51820?publickey=cHVibGlja2V5&address=10.0.0.2/32&mtu=1408&reserved=1,2,3#WG"
        let cfg = try LinkParser.parse(link)
        XCTAssertEqual(cfg.proto, .wireguard)
        XCTAssertEqual(cfg.engine, .singbox)
        XCTAssertEqual(cfg.address, "wg.example.com")
        XCTAssertEqual(cfg.port, 51820)
        XCTAssertEqual(cfg.privateKey, "cHJpdmF0ZWtleQ")
        XCTAssertEqual(cfg.peerPublicKey, "cHVibGlja2V5")
        XCTAssertEqual(cfg.localAddresses, ["10.0.0.2/32"])
        XCTAssertEqual(cfg.mtu, 1408)
        XCTAssertEqual(cfg.reserved, [1, 2, 3])
    }

    func testWireGuardConf() {
        let conf = """
        [Interface]
        PrivateKey = privkeybase64
        Address = 10.0.0.3/32
        MTU = 1408
        [Peer]
        PublicKey = pubkeybase64
        Endpoint = 5.6.7.8:51820
        AllowedIPs = 0.0.0.0/0
        """
        let cfg = LinkParser.parseWireGuardConf(conf, name: "WGConf")
        XCTAssertNotNil(cfg)
        XCTAssertEqual(cfg?.proto, .wireguard)
        XCTAssertEqual(cfg?.address, "5.6.7.8")
        XCTAssertEqual(cfg?.port, 51820)
        XCTAssertEqual(cfg?.privateKey, "privkeybase64")
        XCTAssertEqual(cfg?.peerPublicKey, "pubkeybase64")
        XCTAssertEqual(cfg?.localAddresses, ["10.0.0.3/32"])
        XCTAssertEqual(cfg?.allowedIPs, ["0.0.0.0/0"])
    }

    /// A peer handed out for one private network is the whole reason to keep
    /// `AllowedIPs`: pinning it to `0.0.0.0/0` would make the node a full
    /// tunnel nobody asked for.
    func testWireGuardConfKeepsNarrowAllowedIPs() {
        let conf = """
        [Interface]
        PrivateKey = privkeybase64
        Address = 172.16.4.2/32
        [Peer]
        PublicKey = pubkeybase64
        Endpoint = 5.6.7.8:51820
        AllowedIPs = 172.16.4.0/24, 10.8.0.0/16
        """
        let cfg = LinkParser.parseWireGuardConf(conf, name: "office")
        XCTAssertEqual(cfg?.allowedIPs, ["172.16.4.0/24", "10.8.0.0/16"])
    }

    func testWireGuardURICarriesAllowedIPs() throws {
        let link = "wireguard://cHJpdg@h.com:51820?publickey=cHVi&address=10.0.0.2/32&allowedips=172.16.4.0/24#WG"
        let cfg = try LinkParser.parse(link)
        XCTAssertEqual(cfg.allowedIPs, ["172.16.4.0/24"])
        let rebuilt = try LinkParser.parse(LinkBuilder.link(for: cfg))
        XCTAssertEqual(rebuilt.allowedIPs, ["172.16.4.0/24"])
    }

    func testEngineRouting() {
        XCTAssertEqual(ProxyConfig(name: "", proto: .vless, address: "h", port: 1).engine, .xray)
        XCTAssertEqual(ProxyConfig(name: "", proto: .trojan, address: "h", port: 1).engine, .xray)
        XCTAssertEqual(ProxyConfig(name: "", proto: .hysteria2, address: "h", port: 1).engine, .singbox)
        XCTAssertEqual(ProxyConfig(name: "", proto: .tuic, address: "h", port: 1).engine, .singbox)
        XCTAssertEqual(ProxyConfig(name: "", proto: .wireguard, address: "h", port: 1).engine, .singbox)
        XCTAssertEqual(ProxyConfig(name: "", proto: .anytls, address: "h", port: 1).engine, .singbox)
        XCTAssertEqual(ProxyConfig(name: "", proto: .socks, address: "h", port: 1080).engine, .singbox)
        XCTAssertEqual(ProxyConfig(name: "", proto: .http, address: "h", port: 8080).engine, .singbox)
    }

    func testSocksVariants() throws {
        let s5 = try LinkParser.parse("socks5://alice:s3cr3t@1.2.3.4:1080#S5")
        XCTAssertEqual(s5.proto, .socks)
        XCTAssertEqual(s5.address, "1.2.3.4")
        XCTAssertEqual(s5.port, 1080)
        XCTAssertEqual(s5.username, "alice")
        XCTAssertEqual(s5.password, "s3cr3t")
        XCTAssertEqual(s5.effectiveSocksVersion, "5")
        XCTAssertEqual(s5.name, "S5")

        let s5h = try LinkParser.parse("socks5h://bob@proxy.example.com:1081#S5H")
        XCTAssertEqual(s5h.proto, .socks)
        XCTAssertEqual(s5h.username, "bob")
        XCTAssertNil(s5h.password)
        XCTAssertEqual(s5h.effectiveSocksVersion, "5")

        let s4 = try LinkParser.parse("socks4://legacy@10.0.0.1:1080#S4")
        XCTAssertEqual(s4.proto, .socks)
        XCTAssertEqual(s4.socksVersion, "4")
        XCTAssertEqual(s4.effectiveSocksVersion, "4")
        XCTAssertEqual(s4.username, "legacy")

        let s4a = try LinkParser.parse("socks4a://10.0.0.2:1080#S4A")
        XCTAssertEqual(s4a.proto, .socks)
        XCTAssertEqual(s4a.socksVersion, "4a")
        XCTAssertEqual(s4a.effectiveSocksVersion, "4a")
        XCTAssertNil(s4a.username)

        // v2rayN/Shadowrocket base64 userinfo
        let b64User = Data("alice:p@ss:1".utf8).base64EncodedString()
        let v2 = try LinkParser.parse("socks://\(b64User)@1.2.3.4:1080#V2")
        XCTAssertEqual(v2.username, "alice")
        XCTAssertEqual(v2.password, "p@ss:1")

        // Legacy full-base64 body
        let b64Body = Data("bob:secret@2.3.4.5:1080".utf8).base64EncodedString()
        let legacy = try LinkParser.parse("socks://\(b64Body)#Legacy")
        XCTAssertEqual(legacy.proto, .socks)
        XCTAssertEqual(legacy.address, "2.3.4.5")
        XCTAssertEqual(legacy.port, 1080)
        XCTAssertEqual(legacy.username, "bob")
        XCTAssertEqual(legacy.password, "secret")
        XCTAssertEqual(legacy.name, "Legacy")

        // IPv6 + percent-encoded credentials
        let ipv6 = try LinkParser.parse("socks5://u%3A1:p%402@[2001:db8::1]:1080#V6")
        XCTAssertEqual(ipv6.address, "2001:db8::1")
        XCTAssertEqual(ipv6.port, 1080)
        XCTAssertEqual(ipv6.username, "u:1")
        XCTAssertEqual(ipv6.password, "p@2")

        // Telegram SOCKS link
        let tg = try LinkParser.parse("tg://socks?server=9.8.7.6&port=1080&user=tguser&pass=tgpass#TG")
        XCTAssertEqual(tg.proto, .socks)
        XCTAssertEqual(tg.address, "9.8.7.6")
        XCTAssertEqual(tg.port, 1080)
        XCTAssertEqual(tg.username, "tguser")
        XCTAssertEqual(tg.password, "tgpass")
        XCTAssertEqual(tg.name, "TG")
    }

    func testHTTPAndHTTPSProxyParsing() throws {
        let httpAuth = try LinkParser.parse("http://user:pass@1.2.3.4:8080#Corp")
        XCTAssertEqual(httpAuth.proto, .http)
        XCTAssertEqual(httpAuth.security, .none)
        XCTAssertEqual(httpAuth.username, "user")
        XCTAssertEqual(httpAuth.password, "pass")
        XCTAssertEqual(httpAuth.address, "1.2.3.4")
        XCTAssertEqual(httpAuth.port, 8080)
        XCTAssertEqual(httpAuth.name, "Corp")

        let httpPortOnly = try LinkParser.parse("http://1.2.3.4:3128#Squid")
        XCTAssertEqual(httpPortOnly.proto, .http)
        XCTAssertEqual(httpPortOnly.port, 3128)
        XCTAssertNil(httpPortOnly.username)

        let httpsProxy = try LinkParser.parse(
            "https://u:p@proxy.example.com:8443?sni=cdn.example.com&insecure=1&alpn=h2,http/1.1&fp=chrome&path=/tunnel#HTTPS"
        )
        XCTAssertEqual(httpsProxy.proto, .http)
        XCTAssertEqual(httpsProxy.security, .tls)
        XCTAssertEqual(httpsProxy.sni, "cdn.example.com")
        XCTAssertTrue(httpsProxy.allowInsecure)
        XCTAssertEqual(httpsProxy.alpn, ["h2", "http/1.1"])
        XCTAssertEqual(httpsProxy.fingerprint, "chrome")
        XCTAssertEqual(httpsProxy.path, "/tunnel")

        // Subscription-shaped URLs must NOT be hijacked by LinkParser.parse
        XCTAssertThrowsError(try LinkParser.parse("https://panel.example.com/sub/abc"))
        XCTAssertThrowsError(try LinkParser.parse("http://panel.example.com/s"))
        XCTAssertThrowsError(try LinkParser.parse("https://proxy.example.com"))

        // Explicit parseHTTPProxy accepts bare host and path-bearing URLs
        let bareHTTPS = try LinkParser.parseHTTPProxy("https://proxy.example.com")
        XCTAssertEqual(bareHTTPS.proto, .http)
        XCTAssertEqual(bareHTTPS.security, .tls)
        XCTAssertEqual(bareHTTPS.port, 443)
        XCTAssertNil(bareHTTPS.path)
    }

    func testParseManySkipsInvalid() {
        let text = """
        vless://abc@h1.com:443?encryption=none#A
        not-a-link
        trojan://p@h2.com:443#B
        """
        let result = LinkParser.parseMany(text)
        XCTAssertEqual(result.count, 2)
    }

    func testUnsupportedScheme() {
        XCTAssertThrowsError(try LinkParser.parse("ftp://whatever"))
    }
}

final class XrayConfigBuilderTests: XCTestCase {

    func testVLESSConfigStructure() throws {
        var cfg = ProxyConfig(name: "t", proto: .vless, address: "h.com", port: 443)
        cfg.uuid = "uuid-1"
        cfg.security = .reality
        cfg.publicKey = "pbk"
        cfg.flow = "xtls-rprx-vision"

        let dict = XrayConfigBuilder.build(for: cfg)
        let outbounds = dict["outbounds"] as! [[String: Any]]
        let proxy = outbounds.first { ($0["tag"] as? String) == "proxy" }!
        XCTAssertEqual(proxy["protocol"] as? String, "vless")

        let settings = proxy["settings"] as! [String: Any]
        let vnext = settings["vnext"] as! [[String: Any]]
        XCTAssertEqual(vnext[0]["address"] as? String, "h.com")
        let user = (vnext[0]["users"] as! [[String: Any]])[0]
        XCTAssertEqual(user["id"] as? String, "uuid-1")
        XCTAssertEqual(user["flow"] as? String, "xtls-rprx-vision")

        let stream = proxy["streamSettings"] as! [String: Any]
        XCTAssertEqual(stream["security"] as? String, "reality")
        let reality = stream["realitySettings"] as! [String: Any]
        XCTAssertEqual(reality["publicKey"] as? String, "pbk")
    }

    func testInboundsPresent() throws {
        let cfg = ProxyConfig(name: "t", proto: .trojan, address: "h", port: 1)
        let dict = XrayConfigBuilder.build(for: cfg)
        let inbounds = dict["inbounds"] as! [[String: Any]]
        let protocols = inbounds.compactMap { $0["protocol"] as? String }
        XCTAssertTrue(protocols.contains("socks"))
        XCTAssertTrue(protocols.contains("http"))
    }

    func testProducesValidJSON() throws {
        let cfg = ProxyConfig(name: "t", proto: .shadowsocks, address: "h", port: 1)
        let data = try XrayConfigBuilder.jsonData(for: cfg)
        XCTAssertNoThrow(try JSONSerialization.jsonObject(with: data))
    }

    func testXHTTPStreamSettings() throws {
        var cfg = ProxyConfig(name: "t", proto: .vless, address: "1.2.3.4", port: 443)
        cfg.uuid = "uuid-1"
        cfg.encryption = "mlkem768x25519plus.native.0rtt.SOMEKEY"
        cfg.network = .xhttp
        cfg.security = .reality
        cfg.publicKey = "pbk"
        cfg.sni = "mirror.yandex.ru"
        cfg.host = "cdnjs.cloudflare.com"
        cfg.path = "/p.js"
        cfg.xhttpMode = "stream-up"
        cfg.xPaddingBytes = "100-1000"

        let dict = XrayConfigBuilder.build(for: cfg)
        let outbounds = dict["outbounds"] as! [[String: Any]]
        let proxy = outbounds.first { ($0["tag"] as? String) == "proxy" }!
        let user = (((proxy["settings"] as! [String: Any])["vnext"] as! [[String: Any]])[0]["users"] as! [[String: Any]])[0]
        XCTAssertEqual(user["encryption"] as? String, "mlkem768x25519plus.native.0rtt.SOMEKEY")

        let stream = proxy["streamSettings"] as! [String: Any]
        XCTAssertEqual(stream["network"] as? String, "xhttp")
        let xhttp = stream["xhttpSettings"] as! [String: Any]
        XCTAssertEqual(xhttp["host"] as? String, "cdnjs.cloudflare.com")
        XCTAssertEqual(xhttp["path"] as? String, "/p.js")
        XCTAssertEqual(xhttp["mode"] as? String, "stream-up")
        let extra = xhttp["extra"] as! [String: Any]
        XCTAssertEqual(extra["xPaddingBytes"] as? String, "100-1000")
    }

    func testXHTTPExtraJSONMerged() throws {
        var cfg = ProxyConfig(name: "t", proto: .vless, address: "1.2.3.4", port: 443)
        cfg.uuid = "uuid-1"
        cfg.network = .xhttp
        cfg.security = .reality
        cfg.publicKey = "pbk"
        cfg.sni = "mirror.yandex.ru"
        cfg.path = "/p.js"
        cfg.xhttpMode = "auto"
        cfg.xhttpExtra = #"{"xmux":{"cMaxReuseTimes":"0","maxConcurrency":"8-16"},"xPaddingBytes":"100-200"}"#

        let dict = XrayConfigBuilder.build(for: cfg)
        let outbounds = dict["outbounds"] as! [[String: Any]]
        let proxy = outbounds.first { ($0["tag"] as? String) == "proxy" }!
        let stream = proxy["streamSettings"] as! [String: Any]
        let xhttp = stream["xhttpSettings"] as! [String: Any]
        let extra = xhttp["extra"] as! [String: Any]
        XCTAssertEqual(extra["xPaddingBytes"] as? String, "100-200")
        let xmux = extra["xmux"] as! [String: Any]
        XCTAssertEqual(xmux["cMaxReuseTimes"] as? String, "0")
    }

    func testSocksAndHTTPOutbounds() {
        var socks = ProxyConfig(name: "s", proto: .socks, address: "1.2.3.4", port: 1080)
        socks.username = "u"
        socks.password = "p"
        let socksDict = XrayConfigBuilder.outbound(socks, tag: "proxy")
        XCTAssertEqual(socksDict["protocol"] as? String, "socks")
        let socksServer = ((socksDict["settings"] as! [String: Any])["servers"] as! [[String: Any]])[0]
        XCTAssertEqual(socksServer["address"] as? String, "1.2.3.4")
        XCTAssertEqual(socksServer["port"] as? Int, 1080)
        let socksUser = (socksServer["users"] as! [[String: Any]])[0]
        XCTAssertEqual(socksUser["user"] as? String, "u")
        XCTAssertEqual(socksUser["pass"] as? String, "p")
        XCTAssertNil(socksDict["streamSettings"])

        var http = ProxyConfig(name: "h", proto: .http, address: "proxy.example.com", port: 443)
        http.security = .tls
        http.sni = "proxy.example.com"
        let httpDict = XrayConfigBuilder.outbound(http, tag: "proxy")
        XCTAssertEqual(httpDict["protocol"] as? String, "http")
        let httpServer = ((httpDict["settings"] as! [String: Any])["servers"] as! [[String: Any]])[0]
        XCTAssertNil(httpServer["users"])
        let stream = httpDict["streamSettings"] as! [String: Any]
        XCTAssertEqual(stream["security"] as? String, "tls")
    }
}

final class SingBoxConfigBuilderTests: XCTestCase {

    /// The node's own outbound. Since the builder started emitting a graph,
    /// `proxy` is the selector in front of the nodes rather than the node
    /// itself, so tests look the node up by its stable per-server tag.
    private func node(_ dict: [String: Any], _ cfg: ProxyConfig) -> [String: Any] {
        let outbounds = dict["outbounds"] as! [[String: Any]]
        return outbounds.first { ($0["tag"] as? String) == ProfileTags.server(cfg.id) }!
    }

    func testHysteria2Outbound() throws {
        var cfg = ProxyConfig(name: "t", proto: .hysteria2, address: "h.com", port: 443)
        cfg.password = "pw"
        cfg.sni = "bing.com"
        cfg.obfs = "salamander"
        cfg.obfsPassword = "obfspw"
        cfg.allowInsecure = true

        let dict = SingBoxConfigBuilder.build(for: cfg)
        let proxy = node(dict, cfg)
        XCTAssertEqual(proxy["type"] as? String, "hysteria2")
        XCTAssertEqual(proxy["server"] as? String, "h.com")
        XCTAssertEqual(proxy["server_port"] as? Int, 443)
        XCTAssertEqual(proxy["password"] as? String, "pw")
        let obfs = proxy["obfs"] as! [String: Any]
        XCTAssertEqual(obfs["type"] as? String, "salamander")
        XCTAssertEqual(obfs["password"] as? String, "obfspw")
        let tls = proxy["tls"] as! [String: Any]
        XCTAssertEqual(tls["server_name"] as? String, "bing.com")
        XCTAssertEqual(tls["insecure"] as? Bool, true)
        XCTAssertEqual(tls["alpn"] as? [String], ["h3"])
    }

    func testTUICOutbound() throws {
        var cfg = ProxyConfig(name: "t", proto: .tuic, address: "h.com", port: 443)
        cfg.uuid = "uuid-1"
        cfg.password = "pw"
        cfg.sni = "cf.com"
        cfg.congestionControl = "bbr"
        cfg.udpRelayMode = "native"

        let dict = SingBoxConfigBuilder.build(for: cfg)
        let proxy = node(dict, cfg)
        XCTAssertEqual(proxy["type"] as? String, "tuic")
        XCTAssertEqual(proxy["uuid"] as? String, "uuid-1")
        XCTAssertEqual(proxy["password"] as? String, "pw")
        XCTAssertEqual(proxy["congestion_control"] as? String, "bbr")
        XCTAssertEqual(proxy["udp_relay_mode"] as? String, "native")
    }

    func testInboundsAndDefaults() throws {
        var cfg = ProxyConfig(name: "t", proto: .tuic, address: "h.com", port: 443)
        cfg.uuid = "u"; cfg.password = "p"
        let dict = SingBoxConfigBuilder.build(for: cfg)
        let inbounds = dict["inbounds"] as! [[String: Any]]
        let types = inbounds.compactMap { $0["type"] as? String }
        XCTAssertTrue(types.contains("socks"))
        XCTAssertTrue(types.contains("http"))
        // TUIC defaults applied when link omits them.
        let proxy = node(dict, cfg)
        XCTAssertEqual(proxy["congestion_control"] as? String, "bbr")
        XCTAssertEqual(proxy["udp_relay_mode"] as? String, "native")
    }

    func testProducesValidJSON() throws {
        var cfg = ProxyConfig(name: "t", proto: .hysteria2, address: "h", port: 1)
        cfg.password = "p"
        let data = try SingBoxConfigBuilder.jsonData(for: cfg)
        XCTAssertNoThrow(try JSONSerialization.jsonObject(with: data))
    }

    func testAnyTLSOutbound() throws {
        var cfg = ProxyConfig(name: "t", proto: .anytls, address: "h.com", port: 8443)
        cfg.password = "pw"; cfg.sni = "e.com"
        let dict = SingBoxConfigBuilder.build(for: cfg)
        let proxy = node(dict, cfg)
        XCTAssertEqual(proxy["type"] as? String, "anytls")
        XCTAssertEqual(proxy["password"] as? String, "pw")
        let tls = proxy["tls"] as! [String: Any]
        XCTAssertEqual(tls["server_name"] as? String, "e.com")
    }

    func testWireGuardEndpoint() throws {
        var cfg = ProxyConfig(name: "t", proto: .wireguard, address: "h.com", port: 51820)
        cfg.privateKey = "priv"; cfg.peerPublicKey = "pub"
        cfg.localAddresses = ["10.0.0.2/32"]; cfg.mtu = 1408
        let dict = SingBoxConfigBuilder.build(for: cfg)
        // WireGuard goes in the top-level `endpoints` array, not `outbounds`.
        let endpoints = dict["endpoints"] as! [[String: Any]]
        let ep = endpoints[0]
        XCTAssertEqual(ep["type"] as? String, "wireguard")
        XCTAssertEqual(ep["private_key"] as? String, "priv")
        XCTAssertEqual(ep["mtu"] as? Int, 1408)
        let peer = (ep["peers"] as! [[String: Any]])[0]
        // Nothing said otherwise, so the peer carries everything.
        XCTAssertEqual(peer["allowed_ips"] as? [String], ["0.0.0.0/0", "::/0"])
        XCTAssertEqual(peer["public_key"] as? String, "pub")
        XCTAssertEqual(peer["address"] as? String, "h.com")
        XCTAssertEqual(peer["port"] as? Int, 51820)
        XCTAssertEqual(ep["tag"] as? String, ProfileTags.server(cfg.id))
        // The endpoint is not duplicated as an outbound; the selector in front
        // of it points straight at the endpoint's tag.
        let outTags = (dict["outbounds"] as! [[String: Any]]).compactMap { $0["tag"] as? String }
        XCTAssertFalse(outTags.contains(ProfileTags.server(cfg.id)))
        let selector = (dict["outbounds"] as! [[String: Any]])
            .first { ($0["tag"] as? String) == ProfileTags.defaultSelector }!
        XCTAssertEqual(selector["default"] as? String, ProfileTags.server(cfg.id))
    }

    func testSocksAndHTTPOutbounds() {
        var s5 = ProxyConfig(name: "s5", proto: .socks, address: "1.2.3.4", port: 1080)
        s5.username = "u"; s5.password = "p"
        let s5Dict = SingBoxConfigBuilder.build(for: s5)
        let s5Out = node(s5Dict, s5)
        XCTAssertEqual(s5Out["type"] as? String, "socks")
        XCTAssertEqual(s5Out["version"] as? String, "5")
        XCTAssertEqual(s5Out["username"] as? String, "u")
        XCTAssertEqual(s5Out["password"] as? String, "p")

        var s4 = ProxyConfig(name: "s4", proto: .socks, address: "1.2.3.4", port: 1080)
        s4.socksVersion = "4a"
        let s4Out = node(SingBoxConfigBuilder.build(for: s4), s4)
        XCTAssertEqual(s4Out["version"] as? String, "4a")
        XCTAssertNil(s4Out["username"])

        var https = ProxyConfig(name: "h", proto: .http, address: "proxy.example.com", port: 443)
        https.username = "u"; https.password = "p"
        https.security = .tls; https.sni = "cdn.example.com"; https.allowInsecure = true
        https.path = "/tunnel"
        let hOut = node(SingBoxConfigBuilder.build(for: https), https)
        XCTAssertEqual(hOut["type"] as? String, "http")
        XCTAssertEqual(hOut["path"] as? String, "/tunnel")
        let tls = hOut["tls"] as! [String: Any]
        XCTAssertEqual(tls["enabled"] as? Bool, true)
        XCTAssertEqual(tls["server_name"] as? String, "cdn.example.com")
        XCTAssertEqual(tls["insecure"] as? Bool, true)
    }
}

final class LinkBuilderTests: XCTestCase {

    /// Round-trips a link through parse -> build -> parse and checks key fields.
    private func roundTrip(_ link: String, file: StaticString = #filePath, line: UInt = #line) throws -> ProxyConfig {
        let a = try LinkParser.parse(link)
        let rebuilt = LinkBuilder.link(for: a)
        return try LinkParser.parse(rebuilt)
    }

    func testVLESSRoundTrip() throws {
        let link = "vless://11111111-2222-3333-4444-555555555555@example.com:443?encryption=none&security=reality&sni=www.microsoft.com&fp=chrome&pbk=somekey&sid=abcd&type=tcp&flow=xtls-rprx-vision#MyServer"
        let cfg = try roundTrip(link)
        XCTAssertEqual(cfg.proto, .vless)
        XCTAssertEqual(cfg.uuid, "11111111-2222-3333-4444-555555555555")
        XCTAssertEqual(cfg.security, .reality)
        XCTAssertEqual(cfg.publicKey, "somekey")
        XCTAssertEqual(cfg.flow, "xtls-rprx-vision")
        XCTAssertEqual(cfg.name, "MyServer")
    }

    func testHysteria2RoundTrip() throws {
        let link = "hysteria2://pw@h.com:443?sni=bing.com&obfs=salamander&obfs-password=op&insecure=1#HY2"
        let cfg = try roundTrip(link)
        XCTAssertEqual(cfg.proto, .hysteria2)
        XCTAssertEqual(cfg.password, "pw")
        XCTAssertEqual(cfg.obfs, "salamander")
        XCTAssertEqual(cfg.obfsPassword, "op")
        XCTAssertTrue(cfg.allowInsecure)
    }

    /// A password is percent-decoded exactly once.
    ///
    /// `URLComponents.user` hands back a decoded string already, so decoding it
    /// a second time turned a password that really contains `%40` into one
    /// containing `@` and authenticated as somebody else — or, when it ended in
    /// a bare `%`, decoded to nil and was dropped entirely.
    func testCredentialsAreDecodedOnce() throws {
        for password in ["p%40ss", "100%", "with/slash+plus=eq", "a:b@c"] {
            var cfg = ProxyConfig(name: "N", proto: .hysteria2, address: "h.com", port: 443)
            cfg.password = password
            let back = try LinkParser.parse(LinkBuilder.link(for: cfg))
            XCTAssertEqual(back.password, password)
        }
    }

    /// The delimiters inside a credential are encoded by the builder itself.
    ///
    /// Foundation's own `URLComponents.user` setter does not agree with itself
    /// across macOS versions about `:` and `@`, and a link where they survive
    /// raw splits at the wrong place when it is read back.
    func testUserinfoDelimitersAreEncodedInTheLink() {
        var cfg = ProxyConfig(name: "N", proto: .hysteria2, address: "h.com", port: 443)
        cfg.password = "a:b@c"
        let link = LinkBuilder.link(for: cfg)
        let userinfo = link.dropFirst("hysteria2://".count).prefix { $0 != "@" }
        XCTAssertEqual(String(userinfo), "a%3Ab%40c")
    }

    /// `hysteria2://@host:port` — a panel writing a node whose auth string it
    /// never filled in. The empty userinfo is no password, not a password that
    /// happens to be "", so the node can be reported as incomplete rather than
    /// failing authentication at the server.
    func testHysteria2WithEmptyUserinfoHasNoPassword() throws {
        let cfg = try LinkParser.parse("hysteria2://@37.0.0.1:30555?sni=a.example#N")
        XCTAssertNil(cfg.password)
        XCTAssertEqual(cfg.address, "37.0.0.1")
        XCTAssertEqual(cfg.port, 30555)
    }

    /// Some panels put the auth string in the query instead of the userinfo.
    func testHysteria2AuthFromQuery() throws {
        for key in ["auth", "auth_str", "auth-str", "password"] {
            let cfg = try LinkParser.parse("hysteria2://h.com:443?\(key)=s3cr3t&sni=a.example#N")
            XCTAssertEqual(cfg.password, "s3cr3t", "query key \(key)")
        }
    }

    func testTUICRoundTrip() throws {
        let link = "tuic://uuid-1:pw@h.com:443?sni=cf.com&congestion_control=bbr&udp_relay_mode=native#T"
        let cfg = try roundTrip(link)
        XCTAssertEqual(cfg.proto, .tuic)
        XCTAssertEqual(cfg.uuid, "uuid-1")
        XCTAssertEqual(cfg.password, "pw")
        XCTAssertEqual(cfg.congestionControl, "bbr")
    }

    func testWireGuardRoundTrip() throws {
        let link = "wireguard://cHJpdg@h.com:51820?publickey=cHVi&address=10.0.0.2/32&mtu=1408#WG"
        let cfg = try roundTrip(link)
        XCTAssertEqual(cfg.proto, .wireguard)
        XCTAssertEqual(cfg.privateKey, "cHJpdg")
        XCTAssertEqual(cfg.peerPublicKey, "cHVi")
        XCTAssertEqual(cfg.mtu, 1408)
    }

    func testSocksAndHTTPRoundTrip() throws {
        let s5 = try roundTrip("socks5://alice:p%40ss@1.2.3.4:1080#S5")
        XCTAssertEqual(s5.proto, .socks)
        XCTAssertEqual(s5.username, "alice")
        XCTAssertEqual(s5.password, "p@ss")
        XCTAssertEqual(s5.effectiveSocksVersion, "5")

        let s5NoAuth = try roundTrip("socks5://1.2.3.4:1080#NoAuth")
        XCTAssertNil(s5NoAuth.username)
        XCTAssertNil(s5NoAuth.password)

        let s4 = try roundTrip("socks4://u@1.2.3.4:1080#S4")
        XCTAssertEqual(s4.socksVersion, "4")
        XCTAssertEqual(s4.username, "u")

        let s4a = try roundTrip("socks4a://1.2.3.4:1080#S4A")
        XCTAssertEqual(s4a.socksVersion, "4a")

        let http = try roundTrip("http://u:p@1.2.3.4:8080#H")
        XCTAssertEqual(http.proto, .http)
        XCTAssertEqual(http.security, .none)
        XCTAssertEqual(http.username, "u")
        XCTAssertEqual(http.password, "p")

        let https = try roundTrip("https://u:p@proxy.example.com:8443?sni=cdn.example.com&insecure=1&alpn=h2,http/1.1&fp=chrome&path=/p#HS")
        XCTAssertEqual(https.proto, .http)
        XCTAssertEqual(https.security, .tls)
        XCTAssertEqual(https.sni, "cdn.example.com")
        XCTAssertTrue(https.allowInsecure)
        XCTAssertEqual(https.alpn, ["h2", "http/1.1"])
        XCTAssertEqual(https.fingerprint, "chrome")
        XCTAssertEqual(https.path, "/p")

        let ipv6 = try roundTrip("socks5://u:p@[2001:db8::1]:1080#V6")
        XCTAssertEqual(ipv6.address, "2001:db8::1")
        XCTAssertEqual(ipv6.port, 1080)
        XCTAssertEqual(ipv6.username, "u")
        XCTAssertEqual(ipv6.password, "p")
    }

    // MARK: - Ping transport classification
    //
    // QUIC protocols (Hysteria2/TUIC) get a real QUIC handshake probe; WireGuard
    // has no TCP/QUIC listener so it falls back to ICMP; everything else (incl.
    // AnyTLS, which is TLS-over-TCP) uses a plain TCP connect.

    func testPingStrategyClassification() {
        func cfg(_ proto: ProxyProtocol) -> ProxyConfig {
            ProxyConfig(name: "x", proto: proto, address: "h", port: 443)
        }
        XCTAssertEqual(cfg(.hysteria2).pingStrategy, .quic)
        XCTAssertEqual(cfg(.tuic).pingStrategy, .quic)
        XCTAssertEqual(cfg(.wireguard).pingStrategy, .icmp)
        XCTAssertEqual(cfg(.vless).pingStrategy, .tcp)
        XCTAssertEqual(cfg(.vmess).pingStrategy, .tcp)
        XCTAssertEqual(cfg(.trojan).pingStrategy, .tcp)
        XCTAssertEqual(cfg(.shadowsocks).pingStrategy, .tcp)
        XCTAssertEqual(cfg(.anytls).pingStrategy, .tcp)
        XCTAssertEqual(cfg(.socks).pingStrategy, .tcp)
        XCTAssertEqual(cfg(.http).pingStrategy, .tcp)
    }
}
