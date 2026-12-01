import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'phone_remote_client.dart';

/// Filters LAN / Wi-Fi / Hotspot interfaces (adapted from SendSnap's
/// NetworkInfoService) so VPNs, WSL/Hyper-V virtual switches, and cellular
/// adapters do not pollute auto-discovery or pairing lists.
class LanNetworkHelper {
  static const MethodChannel _channel = MethodChannel('pagelit/remote_net');

  static List<NetworkInterface>? _cachedInterfaces;
  static DateTime? _cacheTimestamp;
  static const Duration _cacheTtl = Duration(seconds: 3);

  static final RegExp _excludedTokenRegex = RegExp(
    r'(^|[^a-z0-9])(lo|lo0|tun|utun|tap|ppp|wg|ipsec|dummy)([0-9]*($|[^a-z0-9]))',
  );

  static void invalidateCache() {
    _cachedInterfaces = null;
    _cacheTimestamp = null;
  }

  /// Acquires Android Wi-Fi multicast lock so UDP discovery packets arrive.
  static Future<void> acquireMulticastLock() async {
    if (!Platform.isAndroid || Platform.environment.containsKey('FLUTTER_TEST')) {
      return;
    }
    try {
      await _channel.invokeMethod<void>('acquireMulticastLock');
    } catch (e) {
      debugPrint('[LanNetworkHelper] acquireMulticastLock note: $e');
    }
  }

  /// Releases Android Wi-Fi multicast lock.
  static Future<void> releaseMulticastLock() async {
    if (!Platform.isAndroid || Platform.environment.containsKey('FLUTTER_TEST')) {
      return;
    }
    try {
      await _channel.invokeMethod<void>('releaseMulticastLock');
    } catch (e) {
      debugPrint('[LanNetworkHelper] releaseMulticastLock note: $e');
    }
  }

  static bool isValidLanInterface(String interfaceName, String ip) {
    if (ip.isEmpty ||
        ip == '0.0.0.0' ||
        ip.startsWith('127.') ||
        ip.startsWith('169.254.')) {
      return false;
    }

    final name = interfaceName.toLowerCase();

    // Cellular / IMS / ePDG adapters
    if (name.contains('rmnet') ||
        name.contains('ccmni') ||
        name.contains('pdp') ||
        name.contains('wwan') ||
        name.contains('clat') ||
        name.contains('radio') ||
        name.contains('cellular') ||
        name.contains('mobile') ||
        name.contains('epdg') ||
        name.contains('ims') ||
        name.contains('qmi') ||
        name.contains('vsnet') ||
        name.contains('dummy')) {
      return false;
    }

    // VPN / tunnel / loopback adapters
    if (name.contains('loopback') ||
        name.contains('wireguard') ||
        name.contains('tailscale') ||
        name.contains('zerotier') ||
        name.contains('openvpn') ||
        _excludedTokenRegex.hasMatch(name)) {
      return false;
    }

    // Desktop virtualized / container adapters
    if (name.contains('vethernet') ||
        name.contains('wsl') ||
        name.contains('hyper-v') ||
        name.contains('virtualbox') ||
        name.contains('vbox') ||
        name.contains('vmware') ||
        name.contains('vmnet') ||
        name.contains('docker') ||
        name.startsWith('br-') ||
        name.startsWith('virbr') ||
        name.contains('teredo') ||
        name.contains('isatap')) {
      return false;
    }

    if (_isCarrierGradeNat(ip) && !_isPrimaryWifiOrLanName(name)) {
      return false;
    }

    if (!_isPrimaryWifiOrLanName(name) && !_isHotspotOrP2pName(name)) {
      if (Platform.isAndroid) return false;
      return _isPrivateRfc1918(ip);
    }

    return true;
  }

  static bool _isPrimaryWifiOrLanName(String lowerName) {
    return lowerName.startsWith('wlan') ||
        lowerName.startsWith('eth') ||
        lowerName.startsWith('en') ||
        lowerName.startsWith('wl') ||
        lowerName.contains('wi-fi') ||
        lowerName.contains('wifi') ||
        lowerName.contains('ethernet') ||
        lowerName.contains('wlan');
  }

  static bool _isHotspotOrP2pName(String lowerName) {
    return lowerName.startsWith('p2p') ||
        lowerName.startsWith('swlan') ||
        lowerName.startsWith('ap') ||
        lowerName.contains('softap') ||
        lowerName.contains('hotspot') ||
        lowerName.contains('local area connection*') ||
        lowerName.startsWith('rndis');
  }

  static bool _isPrivateRfc1918(String ip) {
    if (ip.startsWith('192.168.') || ip.startsWith('10.')) return true;
    final parts = ip.split('.');
    if (parts.length == 4 && parts[0] == '172') {
      final second = int.tryParse(parts[1]) ?? -1;
      return second >= 16 && second <= 31;
    }
    return false;
  }

  static bool _isCarrierGradeNat(String ip) {
    final parts = ip.split('.');
    if (parts.length == 4 && parts[0] == '100') {
      final second = int.tryParse(parts[1]) ?? -1;
      return second >= 64 && second <= 127;
    }
    return false;
  }

  static Future<List<NetworkInterface>> getLanInterfaces({
    bool forceRefresh = false,
  }) async {
    final now = DateTime.now();
    if (!forceRefresh &&
        _cachedInterfaces != null &&
        _cacheTimestamp != null &&
        now.difference(_cacheTimestamp!) < _cacheTtl) {
      return _cachedInterfaces!;
    }

    final primary = <NetworkInterface>[];
    final hotspot = <NetworkInterface>[];
    final other = <NetworkInterface>[];

    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );

      for (final iface in interfaces) {
        final hasValidIp = iface.addresses.any(
          (addr) => isValidLanInterface(iface.name, addr.address),
        );
        if (!hasValidIp) continue;

        final lower = iface.name.toLowerCase();
        if (_isHotspotOrP2pName(lower)) {
          hotspot.add(iface);
        } else if (_isPrimaryWifiOrLanName(lower)) {
          primary.add(iface);
        } else {
          other.add(iface);
        }
      }
    } catch (e) {
      debugPrint('[LanNetworkHelper] getLanInterfaces note: $e');
    }

    final ordered = [...primary, ...hotspot, ...other];
    _cachedInterfaces = ordered;
    _cacheTimestamp = now;
    return ordered;
  }

  static Future<List<String>> getLocalIpAddresses({
    bool forceRefresh = false,
  }) async {
    final orderedIps = <String>[];
    final interfaces = await getLanInterfaces(forceRefresh: forceRefresh);

    for (final iface in interfaces) {
      for (final addr in iface.addresses) {
        final ip = addr.address;
        if (isValidLanInterface(iface.name, ip) && !orderedIps.contains(ip)) {
          orderedIps.add(ip);
        }
      }
    }
    return orderedIps;
  }

  static Future<List<String>> getBroadcastAddresses() async {
    final addresses = <String>{
      '255.255.255.255',
      '224.0.0.1',
      RemoteDiscoveryService.multicastGroup,
    };
    final localIps = await getLocalIpAddresses();
    for (final ip in localIps) {
      final parts = ip.split('.');
      if (parts.length == 4) {
        addresses.add('${parts[0]}.${parts[1]}.${parts[2]}.255');
      }
    }
    return addresses.toList();
  }
}

/// A Pagelit PC Presenter Session discovered automatically on the same Wi-Fi.
class DiscoveredRemoteHost {
  const DiscoveredRemoteHost({
    required this.id,
    required this.pcName,
    required this.presentationTitle,
    required this.host,
    required this.port,
    required this.token,
    required this.lastSeen,
  });

  final String id;
  final String pcName;
  final String presentationTitle;
  final String host;
  final int port;
  final String token;
  final DateTime lastSeen;

  RemotePairingTarget toPairingTarget() =>
      RemotePairingTarget(host: host, port: port, token: token);

  Map<String, dynamic> toJson() => {
        'id': id,
        'pcName': pcName,
        'title': presentationTitle,
        'host': host,
        'port': port,
        'token': token,
      };

  static DiscoveredRemoteHost? fromJson(
    Map<String, dynamic> json, {
    String? fallbackHost,
  }) {
    final rawHost = (json['host'] as String?)?.trim() ?? '';
    final host =
        (rawHost.isEmpty || rawHost == '0.0.0.0') ? (fallbackHost ?? '') : rawHost;
    final port = (json['port'] as num?)?.toInt() ?? 0;
    final token = (json['token'] as String?)?.trim() ?? '';
    if (host.isEmpty || port <= 0 || token.isEmpty) return null;

    final pcName = (json['pcName'] as String?)?.trim();
    final title = (json['title'] as String?)?.trim();
    final id = (json['id'] as String?)?.trim();
    return DiscoveredRemoteHost(
      id: (id == null || id.isEmpty) ? '$host:$port' : id,
      pcName: (pcName == null || pcName.isEmpty) ? 'PC ($host)' : pcName,
      presentationTitle: title ?? '',
      host: host,
      port: port,
      token: token,
      lastSeen: DateTime.now(),
    );
  }
}

/// SendSnap-style zero-config LAN discovery for Pagelit Phone Remote:
/// - UDP Multicast + Subnet Broadcast on port 45679
/// - Fast parallel /24 TCP + HTTP `/discover` fallback sweep on port 45678
class RemoteDiscoveryService {
  RemoteDiscoveryService._();

  static final RemoteDiscoveryService instance = RemoteDiscoveryService._();

  static const int discoveryPort = 45679;
  static const String protocolTag = 'pagelit-remote-v1';
  static const String multicastGroup = '224.0.0.168';

  final ValueNotifier<List<DiscoveredRemoteHost>> discoveredHosts =
      ValueNotifier(const []);

  RawDatagramSocket? _socket;
  Timer? _heartbeatTimer;
  Timer? _cleanupTimer;
  Timer? _sweepTimer;
  final List<Timer> _burstTimers = [];

  bool _running = false;
  bool _isHost = false;
  bool _isSweeping = false;
  int _lifecycleGen = 0;

  String _hostId = '';
  String _pcName = '';
  String _presentationTitle = '';
  int _serverPort = 45678;
  String _token = '';
  Set<String> _localIps = {};
  final Map<String, DiscoveredRemoteHost> _hosts = {};

  bool get isRunning => _running;

  /// Starts announcing this PC Presenter View on the local Wi-Fi.
  Future<void> startAnnouncing({
    required String hostId,
    required String pcName,
    required String presentationTitle,
    required int serverPort,
    required String token,
  }) async {
    _hostId = hostId;
    _pcName = pcName;
    _presentationTitle = presentationTitle;
    _serverPort = serverPort;
    _token = token;
    _isHost = true;

    await _startSocketLoop();
  }

  void updateAnnouncedSession({
    required String presentationTitle,
    required int serverPort,
    required String token,
  }) {
    _presentationTitle = presentationTitle;
    _serverPort = serverPort;
    _token = token;
    if (_running && _isHost) {
      _sendBroadcast('ANNOUNCE');
    }
  }

  /// Starts scanning on the phone for any PC presenting on the same Wi-Fi.
  Future<void> startScanning({int targetServerPort = 45678}) async {
    _isHost = false;
    _serverPort = targetServerPort;
    _hosts.clear();
    discoveredHosts.value = const [];

    await LanNetworkHelper.acquireMulticastLock();
    await _startSocketLoop();
    unawaited(_performSubnetSweep());
  }

  Future<void> triggerBurst() async {
    if (!_running) return;
    LanNetworkHelper.invalidateCache();
    await _refreshLocalIps();
    if (_socket != null) {
      _scheduleInitialBurst();
    }
    if (!_isHost) {
      unawaited(_performSubnetSweep());
    }
  }

  Future<void> _startSocketLoop() async {
    final gen = ++_lifecycleGen;
    _running = true;
    await _refreshLocalIps();
    if (!_running || gen != _lifecycleGen) return;

    await _openSocket(gen);
    if (!_running || gen != _lifecycleGen) return;

    _scheduleInitialBurst();
    _startTimers();
  }

  Future<void> _openSocket(int gen) async {
    try {
      _socket?.close();
    } catch (_) {}
    _socket = null;

    try {
      RawDatagramSocket sock;
      if (!Platform.isWindows) {
        try {
          sock = await RawDatagramSocket.bind(
            InternetAddress.anyIPv4,
            discoveryPort,
            reuseAddress: true,
            reusePort: true,
          );
        } catch (_) {
          sock = await RawDatagramSocket.bind(
            InternetAddress.anyIPv4,
            discoveryPort,
            reuseAddress: true,
          );
        }
      } else {
        sock = await RawDatagramSocket.bind(
          InternetAddress.anyIPv4,
          discoveryPort,
          reuseAddress: true,
        );
      }

      if (!_running || gen != _lifecycleGen) {
        sock.close();
        return;
      }

      sock.broadcastEnabled = true;
      await _joinMulticastOnLanInterfaces(sock);
      _socket = sock;

      sock.listen(
        (RawSocketEvent event) {
          if (event == RawSocketEvent.read) {
            Datagram? d;
            while ((d = sock.receive()) != null) {
              _handleDatagram(d!);
            }
          }
        },
        onError: (_) {},
        onDone: () {
          if (identical(_socket, sock)) {
            _socket = null;
          }
        },
      );
    } catch (e) {
      debugPrint('[RemoteDiscovery] UDP bind note: $e');
    }
  }

  Future<void> _joinMulticastOnLanInterfaces(RawDatagramSocket sock) async {
    final group = InternetAddress(multicastGroup);
    bool joined = false;
    try {
      final ifaces = await LanNetworkHelper.getLanInterfaces();
      for (final iface in ifaces) {
        try {
          sock.joinMulticast(group, iface);
          joined = true;
        } catch (_) {}
      }
    } catch (_) {}

    if (!joined) {
      try {
        sock.joinMulticast(group);
      } catch (_) {}
    }
  }

  Future<void> _refreshLocalIps() async {
    try {
      final ips = await LanNetworkHelper.getLocalIpAddresses();
      _localIps = ips.toSet();
    } catch (_) {}
  }

  void _startTimers() {
    _heartbeatTimer?.cancel();
    _heartbeatTimer = Timer.periodic(const Duration(milliseconds: 1500), (_) {
      if (_running) {
        _sendBroadcast(_isHost ? 'ANNOUNCE' : 'DISCOVER');
      }
    });

    _cleanupTimer?.cancel();
    _sweepTimer?.cancel();
    if (!_isHost) {
      _cleanupTimer = Timer.periodic(const Duration(seconds: 4), (_) {
        if (_running) _pruneStaleHosts();
      });
      _sweepTimer = Timer.periodic(const Duration(seconds: 8), (_) {
        if (_running && !_isHost) {
          unawaited(_performSubnetSweep());
        }
      });
    }
  }

  void _scheduleInitialBurst() {
    _cancelBurstTimers();
    final type = _isHost ? 'ANNOUNCE' : 'DISCOVER';
    _sendBroadcast(type);
    for (final ms in const [150, 400, 900]) {
      _burstTimers.add(
        Timer(Duration(milliseconds: ms), () {
          if (_running) _sendBroadcast(type);
        }),
      );
    }
  }

  void _cancelBurstTimers() {
    for (final t in _burstTimers) {
      t.cancel();
    }
    _burstTimers.clear();
  }

  void _handleDatagram(Datagram d) {
    try {
      final msg = utf8.decode(d.data, allowMalformed: true);
      final json = jsonDecode(msg);
      if (json is! Map<String, dynamic>) return;
      if (json['protocol'] != protocolTag) return;

      final type = json['type'] as String?;
      final senderIp = d.address.address;

      if (_isHost) {
        if (type == 'DISCOVER') {
          _sendDirect(d.address, discoveryPort, 'ANNOUNCE');
          if (d.port != discoveryPort) {
            _sendDirect(d.address, d.port, 'ANNOUNCE');
          }
        }
        return;
      }

      // Client (phone) side
      if (_localIps.contains(senderIp)) return;

      if (type == 'BYE') {
        final byeId = (json['id'] as String?) ?? '';
        if (byeId.isNotEmpty && _hosts.remove(byeId) != null) {
          _emitHosts();
        }
        return;
      }

      if (type == 'ANNOUNCE') {
        final parsed = DiscoveredRemoteHost.fromJson(
          json,
          fallbackHost: senderIp,
        );
        if (parsed != null) {
          _upsertHost(parsed);
        }
      }
    } catch (_) {}
  }

  Map<String, dynamic> _buildPayload(String type, {String? preferredHost}) {
    final map = <String, dynamic>{
      'protocol': protocolTag,
      'type': type,
    };
    if (_isHost) {
      map.addAll({
        'id': _hostId,
        'pcName': _pcName,
        'title': _presentationTitle,
        'host': preferredHost ?? (_localIps.isNotEmpty ? _localIps.first : ''),
        'port': _serverPort,
        'token': _token,
      });
    }
    return map;
  }

  Future<void> _sendBroadcast(String type) async {
    final sock = _socket;
    if (!_running || sock == null) return;
    try {
      final broadcastIps = await LanNetworkHelper.getBroadcastAddresses();
      final bytes = utf8.encode(jsonEncode(_buildPayload(type)));
      for (final ip in broadcastIps) {
        try {
          sock.send(bytes, InternetAddress(ip), discoveryPort);
        } catch (_) {}
      }
    } catch (_) {}
  }

  void _sendDirect(InternetAddress address, int port, String type) {
    final sock = _socket;
    if (!_running || sock == null) return;
    try {
      final matchingHost = _pickMatchingLocalIp(address.address);
      final bytes = utf8.encode(
        jsonEncode(_buildPayload(type, preferredHost: matchingHost)),
      );
      sock.send(bytes, address, port);
    } catch (_) {}
  }

  String? _pickMatchingLocalIp(String peerIp) {
    final parts = peerIp.split('.');
    if (parts.length == 4) {
      final prefix = '${parts[0]}.${parts[1]}.${parts[2]}.';
      for (final local in _localIps) {
        if (local.startsWith(prefix)) return local;
      }
    }
    return _localIps.isNotEmpty ? _localIps.first : null;
  }

  /// Fast parallel /24 subnet sweep using raw TCP reachability + HTTP `/discover`.
  Future<void> _performSubnetSweep() async {
    if (_isSweeping || _isHost || !_running) return;
    _isSweeping = true;
    try {
      final ips = await LanNetworkHelper.getLocalIpAddresses();
      if (ips.isEmpty) return;

      final seenPrefixes = <String>{};
      final targets = <String>[];
      for (final localIp in ips) {
        final parts = localIp.split('.');
        if (parts.length != 4) continue;
        final prefix = '${parts[0]}.${parts[1]}.${parts[2]}.';
        if (!seenPrefixes.add(prefix)) continue;

        final myOctet = int.tryParse(parts[3]) ?? -1;
        for (final octet in _buildPrioritizedOctets(myOctet)) {
          targets.add('$prefix$octet');
        }
      }
      if (targets.isEmpty) return;

      int cursor = 0;
      const maxWorkers = 64;
      final workers = targets.length < maxWorkers ? targets.length : maxWorkers;

      Future<void> runWorker() async {
        while (_running && !_isHost) {
          final idx = cursor++;
          if (idx >= targets.length) break;
          final host = await fastProbeHttpHost(targets[idx], _serverPort);
          if (host != null && _running && !_isHost) {
            _upsertHost(host);
          }
        }
      }

      await Future.wait(List.generate(workers, (_) => runWorker()));
    } catch (e) {
      debugPrint('[RemoteDiscovery] Subnet sweep note: $e');
    } finally {
      _isSweeping = false;
    }
  }

  static List<int> _buildPrioritizedOctets(int myLastOctet) {
    final added = <int>{};
    final result = <int>[];

    void addIfValid(int host) {
      if (host >= 1 && host <= 254 && host != myLastOctet && added.add(host)) {
        result.add(host);
      }
    }

    if (myLastOctet >= 1 && myLastOctet <= 254) {
      for (int offset = 1; offset <= 25; offset++) {
        addIfValid(myLastOctet + offset);
        addIfValid(myLastOctet - offset);
      }
    }
    for (int h = 1; h <= 40; h++) {
      addIfValid(h);
    }
    for (int h = 100; h <= 160; h++) {
      addIfValid(h);
    }
    for (int h = 1; h <= 254; h++) {
      addIfValid(h);
    }
    return result;
  }

  /// Fast TCP connect check followed by HTTP `GET /discover`.
  static Future<DiscoveredRemoteHost?> fastProbeHttpHost(
    String ip,
    int port, {
    Duration connectTimeout = const Duration(milliseconds: 350),
  }) async {
    Socket? socket;
    try {
      socket = await Socket.connect(ip, port, timeout: connectTimeout);
      socket.destroy();
      socket = null;
      return await probeHttpHost(ip, port);
    } catch (_) {
      socket?.destroy();
      return null;
    }
  }

  /// Queries `http://<ip>:<port>/discover` and parses the [DiscoveredRemoteHost].
  static Future<DiscoveredRemoteHost?> probeHttpHost(
    String ip,
    int port, {
    Duration timeout = const Duration(milliseconds: 900),
  }) async {
    final client = HttpClient()..connectionTimeout = timeout;
    try {
      final req = await client
          .getUrl(Uri.parse('http://$ip:$port/discover'))
          .timeout(timeout);
      final res = await req.close().timeout(timeout);
      if (res.statusCode != HttpStatus.ok) return null;
      final body = await utf8.decoder.bind(res).join().timeout(timeout);
      final json = jsonDecode(body);
      if (json is! Map<String, dynamic>) return null;
      if (json['protocol'] != protocolTag) return null;
      return DiscoveredRemoteHost.fromJson(
        json,
        fallbackHost: ip,
      );
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  void _upsertHost(DiscoveredRemoteHost host) {
    _hosts[host.id] = host;
    _emitHosts();
  }

  void _pruneStaleHosts() {
    final now = DateTime.now();
    var removed = false;
    _hosts.removeWhere((_, host) {
      final stale = now.difference(host.lastSeen).inSeconds > 14;
      if (stale) removed = true;
      return stale;
    });
    if (removed) _emitHosts();
  }

  void _emitHosts() {
    final list = _hosts.values.toList()
      ..sort((a, b) => a.pcName.compareTo(b.pcName));
    discoveredHosts.value = list;
  }

  Future<void> stop() async {
    _lifecycleGen++;
    final wasHost = _isHost;
    if (_running && wasHost && _socket != null) {
      await _sendBroadcast('BYE');
    }
    _running = false;
    _cancelBurstTimers();
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
    _cleanupTimer?.cancel();
    _cleanupTimer = null;
    _sweepTimer?.cancel();
    _sweepTimer = null;

    try {
      _socket?.close();
    } catch (_) {}
    _socket = null;
    _hosts.clear();
    discoveredHosts.value = const [];

    if (!wasHost) {
      await LanNetworkHelper.releaseMulticastLock();
    }
  }
}
