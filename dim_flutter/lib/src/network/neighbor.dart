import 'package:dim_client/ok.dart';
import 'package:dim_client/common.dart';

import '../client/shared.dart';
import '../models/config.dart';
import '../models/station.dart';
import '../utils/host.dart';

/// get nearest station, chosen provider first
Future<NeighborInfo?> getNeighborStation() async {
  GlobalVariable shared = GlobalVariable();
  SessionDBI database = shared.database;
  try {
    await _updateStations(database);
  } catch (e, st) {
    Log.error('failed to update stations: $e, $st');
  }
  NeighborInfo? fast;
  // check service provider
  List<ProviderInfo> providers = await database.allProviders();
  List<StationInfo> stations;
  List<NeighborInfo> candidates;
  for (var item in providers) {
    stations = await database.allStations(provider: item.identifier);
    if (stations.isEmpty) {
      Log.error('no station in provider: $item');
      continue;
    }
    Log.info('got ${stations.length} station(s) in provider: $item');
    // check first station after sorted
    candidates = await NeighborInfo.fromList(stations);
    candidates = NeighborInfo.sortStations(candidates);
    if (fast == null) {
      // take the first one whatever,
      // if it's tested before, then return it
      // else, check the other providers
      fast = candidates.first;
      if (fast.responseTime != null) {
        Log.info('chose the fast station: $fast, provider: $item');
        break;
      }
    } else if (candidates.first.responseTime != null) {
      // there is a candidate from another provider before,
      // but it's not tested yet,
      // if this provider's first station is tested, then return it
      fast = candidates.first;
      Log.info('chose the fast station: $fast, provider: $item');
      break;
    }
  }
  return fast;
}

Future<bool> _updateStations(SessionDBI database) async {
  // 1. get stations from config
  Config config = Config();
  ID? pid = config.provider;
  List<Map> stations = config.stations;
  if (pid == null || stations.isEmpty) {
    assert(false, 'config error: $config');
    return false;
  }

  // 2. check service provider
  List<ProviderInfo> providers = await database.allProviders();
  if (providers.isEmpty) {
    // database empty, add first provider
    if (await database.addProvider(pid, chosen: 1)) {
      Log.warning('first provider added: $pid');
    } else {
      Log.error('failed to add provider: $pid');
      return false;
    }
  } else {
    // check with providers from database
    bool exists = false;
    for (var item in providers) {
      if (item.identifier == pid) {
        exists = true;
        break;
      }
    }
    if (!exists) {
      if (await database.addProvider(pid, chosen: 0)) {
        Log.warning('provider added: $pid');
      } else {
        Log.error('failed to add provider: $pid');
        return false;
      }
    }
  }

  // 3. check neighbor stations
  List<StationInfo> currentStations = await database.allStations(provider: pid);
  for (Map item in stations) {
    Object? value = item['host'];
    if (value is! String) {
      Log.warning('station host error: $item');
      continue;
    }
    // canonical form: an IPv6 literal keeps its brackets, a domain name is
    // lowercased and its trailing root dot removed, so that the same endpoint
    // written differently is not treated as two stations
    String host = HostUtils.normalize(value);
    int? port = HostUtils.parsePort(item['port'] ?? 9394);
    if (port == null) {
      Log.warning('station port error: $item');
      continue;
    }
    if (host.isEmpty || !HostUtils.isValid(host)) {
      Log.warning('station host error: $item');
      continue;
    }
    if (_stationExists(host, port, currentStations)) {
      Log.debug('station exists: $item');
    } else if (await database.addStation(null, host: host, port: port, provider: pid)) {
      Log.warning('station added: $item, $pid');
    } else {
      Log.error('failed to add station: $item');
      return false;
    }
  }

  // OK
  return true;
}

bool _stationExists(String host, int port, List<StationInfo> stations) {
  String key = HostUtils.format(host, port);
  for (var item in stations) {
    // compare in canonical form: the rows written by an older version may
    // carry a non-canonical host ('Example.com', 'example.com.', bare IPv6)
    if (HostUtils.format(item.host, item.port) == key) {
      return true;
    }
  }
  return false;
}
