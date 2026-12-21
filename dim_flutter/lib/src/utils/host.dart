import 'dart:io';


///  Host utilities for the endpoint configurations
///  ('stations', 'magpie-bridges', ...)
///
///  A host may be an IPv4 address, an IPv6 address (bare or bracketed)
///  or a domain name.
///
///  The canonical form kept in the database and in the config uses the URI
///  authority syntax: an IPv6 literal is bracketed ('[::1]'). The transport
///  layer builds the WebSocket URI by plain string concatenation
///  ('ws://$host:$port/'), where a bare IPv6 literal would be ambiguous with
///  the port separator.
///
abstract class HostUtils {

  /// Canonical form of the host:
  ///  - IPv4 address  -> '1.2.3.4'
  ///  - IPv6 address  -> '[::1]' (lowercase, compressed)
  ///  - domain name   -> 'example.com' (lowercase, root dot removed)
  static String normalize(String host) {
    var text = toBare(host);
    if (text.isEmpty) {
      return text;
    }
    var ip = InternetAddress.tryParse(text);
    if (ip != null) {
      // 'address' echoes the input text (e.g. '01.2.3.4' or '2001:DB8::1'
      // would be kept as written), so format from the bytes instead
      return ip.type == InternetAddressType.IPv6
          ? '[${_formatIPv6(ip.rawAddress)}]'
          : ip.rawAddress.join('.');
    }
    // domain names are case-insensitive
    text = text.toLowerCase();
    // the root label (trailing dot) is optional in an FQDN
    while (text.endsWith('.')) {
      text = text.substring(0, text.length - 1);
    }
    return text;
  }

  /// Bare form: brackets removed, which is what [InternetAddress] accepts.
  static String toBare(String host) {
    var text = host.trim();
    if (text.length > 1 && text.startsWith('[') && text.endsWith(']')) {
      text = text.substring(1, text.length - 1).trim();
    }
    return text;
  }

  /// Authority form: bracketed for an IPv6 literal, bare otherwise.
  /// Idempotent, and the same string that [normalize] keeps.
  static String toAuthority(String host) => normalize(host);

  /// 'host:port' in authority form, e.g. '1.2.3.4:9394', '[::1]:9394'
  static String format(String host, int port) => '${normalize(host)}:$port';

  /// Text form of an IPv6 address from its 16 raw bytes: lowercase hex
  /// without leading zeros, the longest run of zero groups compressed to
  /// '::' (RFC 5952), so that every spelling of one address maps to one key.
  static String _formatIPv6(List<int> raw) {
    List<String> groups = [];
    for (var i = 0; i + 1 < raw.length; i += 2) {
      groups.add(((raw[i] << 8) | raw[i + 1]).toRadixString(16));
    }
    int start = -1;
    int length = 0;
    int bestStart = -1;
    int bestLength = 0;
    for (var i = 0; i < groups.length; i++) {
      if (groups[i] == '0') {
        if (start < 0) {
          start = i;
          length = 0;
        }
        length += 1;
        if (length > bestLength) {
          bestStart = start;
          bestLength = length;
        }
      } else {
        start = -1;
        length = 0;
      }
    }
    if (bestLength < 2) {
      return groups.join(':');
    }
    String head = groups.sublist(0, bestStart).join(':');
    String tail = groups.sublist(bestStart + bestLength).join(':');
    return '$head::$tail';
  }

  ///  Host kinds
  /// ~~~~~~~~~~~~

  static InternetAddressType? _type(String host) =>
      InternetAddress.tryParse(toBare(host))?.type;

  static bool isIPv4(String host) => _type(host) == InternetAddressType.IPv4;

  static bool isIPv6(String host) => _type(host) == InternetAddressType.IPv6;

  static bool isIP(String host) => _type(host) != null;

  /// A hostname or a domain name: dot-separated labels, each 1~63 characters
  /// of [a-z0-9-] not starting/ending with a hyphen. A single label
  /// ('localhost', 'dim-server') is accepted for LAN deployments, and the
  /// TLD may carry digits ('xn--fiqs8s') for the punycode form of an IDN.
  static bool isDomainName(String host) {
    var text = host.trim().toLowerCase();
    while (text.endsWith('.')) {
      text = text.substring(0, text.length - 1);
    }
    if (text.isEmpty || text.length > 253) {
      return false;
    }
    List<String> labels = text.split('.');
    for (var label in labels) {
      if (!_label.hasMatch(label)) {
        return false;
      }
    }
    // all-numeric labels: a malformed IP address, not a domain name
    if (labels.every((label) => int.tryParse(label) != null)) {
      return false;
    }
    return true;
  }

  static final RegExp _label = RegExp(r'^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$');

  static bool isValid(String host) => isIP(host) || isDomainName(host);

  /// The port of a connection endpoint: 1 ~ 65535.
  ///
  /// @return the port as an int, or null when [value] is not usable -> the
  ///         call site gets the validation and the type promotion at once
  static int? parsePort(Object? value) =>
      value is int && value > 0 && value <= 0xFFFF ? value : null;

  /// A dialable IPv4 literal. The data plane socket is bound to anyIPv4, so
  /// an IPv6 literal can never be reached; the unspecified, broadcast and
  /// multicast addresses name no remote host either.
  ///
  /// @return the address, or null when [host] is not a dialable IPv4 literal
  static InternetAddress? parseIPv4(Object? host) {
    if (host is! String) {
      return null;
    }
    final ip = InternetAddress.tryParse(toBare(host));
    if (ip == null || ip.type != InternetAddressType.IPv4 ||
        ip.isMulticast ||
        ip.address == '0.0.0.0' || ip.address == '255.255.255.255') {
      return null;
    }
    return ip;
  }

  ///  Resolve
  /// ~~~~~~~~~
  ///
  /// @param host - IPv4/IPv6 literal or domain name
  /// @return the IPv4 addresses to dial - the magpipe socket is bound to
  ///         IPv4 only, so an AAAA answer is not usable. An IPv4 literal
  ///         yields itself, an IPv6 literal yields nothing.
  static Future<List<InternetAddress>> resolveAll(String host) async {
    var bare = toBare(host);
    if (bare.isEmpty) {
      return const [];
    }
    var ip = InternetAddress.tryParse(bare);
    if (ip != null) {
      return ip.type == InternetAddressType.IPv4 ? [ip] : const [];
    }
    List<InternetAddress> list;
    try {
      list = await InternetAddress.lookup(bare);
    } on SocketException {
      return const [];
    }
    return [
      for (var item in list)
        if (item.type == InternetAddressType.IPv4) item
    ];
  }

}
