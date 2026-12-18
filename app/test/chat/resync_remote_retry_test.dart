import 'dart:async';

import 'package:dsh_app/state/chat_state.dart';
import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_app/state/hosts_state.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FixedHost extends ActiveHostController {
  _FixedHost(this.host);
  final HostRef host;

  @override
  HostRef build() => host;
}

class _CountingRemote extends RemoteConnectionController {
  _CountingRemote(super.host, this.retries);
  final List<HostRef> retries;

  @override
  Future<HostConnection?> build() async => null;

  @override
  void retry() => retries.add(host);
}

class _Host {
  final links = <_Link>[];
  int follows = 0;

  DshClient client() => DshClient.withCarrier(_Carrier(this));
}

class _Carrier extends DshCarrier {
  _Carrier(this.host);
  final _Host host;

  @override
  String get kind => 'controlled';
  @override
  DshTracer? get tracer => null;

  @override
  Future<RpcResult> call(String endpoint, Map<String, Object?> args, {Duration? timeout}) async {
    if (endpoint == 'session/projections') return const RpcOk(null);
    throw StateError('unexpected RPC $endpoint');
  }

  @override
  Future<DshMuxLink> openLink(MuxOptions options) async {
    final link = _Link(host, 'client-${host.links.length + 1}');
    host.links.add(link);
    return link;
  }

  @override
  Future<void> close() async {}
}

class _Link implements DshMuxLink {
  _Link(this.host, this.clientId);
  final _Host host;
  final String clientId;
  late DshMuxFrameHandler onFrame;
  String? eventsId;
  bool closed = false;

  void item(String stream, Object? value) {
    if (!closed) onFrame({'type': 'item', 'streamId': stream, 'value': value});
  }

  @override
  void start({required DshMuxFrameHandler onFrame, required DshMuxLossHandler onLost}) {
    this.onFrame = onFrame;
  }

  @override
  void open(String streamId, String endpoint, Map<String, Object?> payload) {
    if (endpoint == r'$events') {
      eventsId = streamId;
      scheduleMicrotask(() => item(eventsId!, {
            'type': 'ready',
            'clientId': clientId,
            'host': {'home': '/home'},
          }));
      return;
    }
    if (endpoint != 'session/follow') throw StateError('unexpected stream $endpoint');
    host.follows++;
    scheduleMicrotask(() => item(streamId, {
          'type': 'snapshot',
          'header': {'version': 4, 'id': 's', 'createdAt': 1800000000000, 'cwd': '/$clientId'},
          'cursor': -1,
          'records': <Object?>[],
          'hasMore': false,
          'projections': {'asOfSeq': -1, 'values': <String, Object?>{}},
        }));
  }

  @override
  void cancel(String streamId) {}
  @override
  void sendItem(String streamId, Object? value) => throw StateError('no uplink');
  @override
  void endUplink(String streamId) => throw StateError('no uplink');
  @override
  Future<void> close(int code, String reason) async => closed = true;
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<({_Host host, DshClient client, ProviderContainer container, List<HostRef> retries})> start(
    WidgetTester tester, {
    required HostRef active,
  }) async {
    final host = _Host();
    final client = host.client();
    await client.mux.ready();
    final retries = <HostRef>[];
    final container = ProviderContainer(
      overrides: [
        activeHostProvider.overrideWith(() => _FixedHost(active)),
        activeConnectionProvider.overrideWithValue(
          AsyncData(HostConnection(
            client: client,
            label: active.isLocal ? 'same host' : 'pc',
            isLocal: active.isLocal,
            kind: active.kind,
            hostId: active.id,
          )),
        ),
        if (!active.isLocal) remoteConnectionProvider(active).overrideWith(() => _CountingRemote(active, retries)),
      ],
    );
    container.listen(chatProvider('s'), (_, _) {});
    // Production keeps the remote connection alive because the active connection
    // provider watches it; without that watch the resync read would create and
    // immediately dispose an autoDispose provider (a pending timer in this test).
    if (!active.isLocal) container.listen(remoteConnectionProvider(active), (_, _) {});
    addTearDown(() async {
      container.dispose();
      await client.close();
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    expect(container.read(chatProvider('s')).controlReady, isTrue);
    return (host: host, client: client, container: container, retries: retries);
  }

  testWidgets('resync also rebuilds a mux that still claims connected', (tester) async {
    final pc = HostRef.ssh('pc');
    final h = await start(tester, active: pc);
    final links = h.host.links.length;
    final follows = h.host.follows;
    expect(await h.container.read(chatProvider('s').notifier).resync(), isTrue);
    expect(h.host.links.length, links + 1, reason: 'a connected-but-stale mux must be replaced');
    expect(h.host.follows, follows + 1);
    // The rebuilt mux schedules the watch's 3s host-request re-forward timer.
    await tester.pump(const Duration(seconds: 4));
  });

  testWidgets('resync kicks the remote link before reopening the follow', (tester) async {
    final pc = HostRef.ssh('pc');
    final h = await start(tester, active: pc);
    final follows = h.host.follows;
    expect(await h.container.read(chatProvider('s').notifier).resync(), isTrue);
    expect(h.retries, [pc], reason: 'the dead link must be retried, not only the mux');
    expect(h.host.follows, follows + 1);
    await tester.pump(const Duration(seconds: 4));
  });

  testWidgets('resync on the local host has no remote link to retry', (tester) async {
    final h = await start(tester, active: HostRef.local);
    final follows = h.host.follows;
    expect(await h.container.read(chatProvider('s').notifier).resync(), isTrue);
    expect(h.retries, isEmpty);
    expect(h.host.follows, follows + 1);
  });
}
