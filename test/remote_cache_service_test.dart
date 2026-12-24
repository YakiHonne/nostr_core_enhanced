import 'package:flutter_test/flutter_test.dart';
import 'package:nostr_core_enhanced/cache/remote_cache_service.dart';
import 'package:nostr_core_enhanced/nostr/nostr.dart';
import 'package:nostr_core_enhanced/nostr/remote_cache_event.dart';

void main() {
  test('without an address nothing connects and queries end at once', () async {
    final service = RemoteCacheService(cacheUrl: '');
    expect(service.isEnabled, isFalse);

    await service.connectCache();
    await service.reconnect();
    expect(service.connectionStatus, 0);
    expect(service.cacheSocket, isNull);

    final id = await service
        .doQuery(
          filter: RemoteCacheFilter(
            type: RemoteCacheEventsType.trendingUsers24,
          ),
          eventCallBack: (_) => fail('no event expected'),
        )
        .timeout(const Duration(seconds: 1));
    expect(id, isEmpty);
    expect(service.requestsMap, isEmpty);
  });
}
