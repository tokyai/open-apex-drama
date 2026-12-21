import 'dart:convert';
import 'dart:io';

import 'package:apexduanju/app_state/update_channel_prefs.dart';
import 'package:apexduanju/services/update_manifest.dart';
import 'package:apexduanju/services/update_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 本仓库某个 tag 下的 Release 资产地址（真实 API 返回的就是这个形态）。
String gh(String tag, String name) =>
    'https://github.com/Sxuan-Coder/open-apex-drama/releases/download/$tag/$name';

const String releasePage =
    'https://github.com/Sxuan-Coder/open-apex-drama/releases/latest';

const String apkDigest =
    'sha256:89af5211e781c5bd478f4d44bd809ba214b07ee89e69947bc8cde7ad1de297ce';

void main() {
  late HttpServer server;
  late String base;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = 'http://127.0.0.1:${server.port}';
  });

  tearDown(() async {
    await server.close(force: true);
  });

  // Linux 早期整体禁用应用内更新；现在与桌面其余两个平台一样走检查，
  // 只是资产后缀换成 tar.gz。这里同时盯住「不再短路」和「挑对资产」。
  test('Linux 会请求 Release 并挑出 linux-x64 tar.gz', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    try {
      int requests = 0;
      server.listen((HttpRequest request) {
        requests++;
        final String body = jsonEncode(<String, dynamic>{
          'tag_name': 'v1.5.1',
          'body': 'linux',
          'assets': <Map<String, String>>[
            <String, String>{
              'name': 'ApexDrama-v1.5.1-arm64-v8a.apk',
              'browser_download_url': gh(
                'v1.5.1',
                'ApexDrama-v1.5.1-arm64-v8a.apk',
              ),
              'digest': apkDigest,
            },
            <String, String>{
              'name': 'ApexDrama-1.5.1-windows-x64-setup.exe',
              'browser_download_url': gh(
                'v1.5.1',
                'ApexDrama-1.5.1-windows-x64-setup.exe',
              ),
            },
            // 源码包也是 tar.gz，宽松匹配会挑错：必须认 linux-x64。
            <String, String>{
              'name': 'ApexDrama-1.5.1-source.tar.gz',
              'browser_download_url': gh(
                'v1.5.1',
                'ApexDrama-1.5.1-source.tar.gz',
              ),
            },
            <String, String>{
              'name': 'ApexDrama-1.5.1-linux-x64.tar.gz',
              'browser_download_url': gh(
                'v1.5.1',
                'ApexDrama-1.5.1-linux-x64.tar.gz',
              ),
              'digest': 'sha256:${apkDigest.substring(7).toUpperCase()}',
            },
          ],
        });
        request.response
          ..statusCode = HttpStatus.ok
          ..write(body);
        request.response.close();
      });
      final UpdateInfo? info = await UpdateService.check(
        '1.5.0',
        useCache: false,
        apiUrl: '$base/latest',
        manifestUrls: <String>['$base/updates.json'],
        targetOverride: UpdateTarget.linux,
      );
      expect(requests, 1);
      expect(info?.version, '1.5.1');
      expect(
        info?.downloadUrl,
        gh('v1.5.1', 'ApexDrama-1.5.1-linux-x64.tar.gz'),
      );
      // 只取被选中那份资产的摘要，且归一成小写十六进制。
      expect(info?.sha256, apkDigest.substring(7));
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  test('clearCache 清掉两通道全部检查缓存，保留通道偏好与镜像测速缓存', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'update.checkedAt': 1,
      'update.version': '1.8.0',
      'update.notes': 'n',
      'update.downloadUrl': 'u',
      'update.publishedAt': 'p',
      'update.isPrerelease': true,
      'update.sha256': 's',
      'update.checkedAt.prerelease': 1,
      'update.version.prerelease': '1.8.3',
      'update.notes.prerelease': 'np',
      'update.downloadUrl.prerelease': 'up',
      'update.publishedAt.prerelease': 'pp',
      'update.isPrerelease.prerelease': true,
      'update.sha256.prerelease': 'sp',
      'update.channel.v1': 'prerelease',
      'update.mirrorOrder': <String>['xget'],
      'update.mirrorProbedAt': 1,
    });
    await UpdateService.clearCache();
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    for (final String key in <String>[
      'update.checkedAt',
      'update.version',
      'update.notes',
      'update.downloadUrl',
      'update.publishedAt',
      'update.isPrerelease',
      'update.sha256',
      'update.checkedAt.prerelease',
      'update.version.prerelease',
      'update.notes.prerelease',
      'update.downloadUrl.prerelease',
      'update.publishedAt.prerelease',
      'update.isPrerelease.prerelease',
      'update.sha256.prerelease',
    ]) {
      expect(prefs.containsKey(key), isFalse, reason: key);
    }
    expect(prefs.getString('update.channel.v1'), 'prerelease');
    expect(prefs.getStringList('update.mirrorOrder'), <String>['xget']);
    expect(prefs.getInt('update.mirrorProbedAt'), 1);
  });

  test('Linux 缺少 linux-x64 资产时回退 Release 页面', () async {
    server.listen((HttpRequest request) {
      final String body = jsonEncode(<String, dynamic>{
        'tag_name': 'v1.5.1',
        'body': 'no linux asset',
        'assets': <Map<String, String>>[
          <String, String>{
            'name': 'ApexDrama-1.5.1-windows-x64-setup.exe',
            'browser_download_url': 'https://example.com/setup.exe',
          },
          <String, String>{
            'name': 'ApexDrama-1.5.1-linux-x64.tar.gz.sha256',
            'browser_download_url': 'https://example.com/x.sha256',
          },
        ],
      });
      request.response
        ..statusCode = HttpStatus.ok
        ..write(body);
      request.response.close();
    });
    final UpdateInfo? info = await UpdateService.check(
      '1.5.0',
      useCache: false,
      apiUrl: '$base/latest',
      manifestUrls: <String>['$base/updates.json'],
      targetOverride: UpdateTarget.linux,
    );
    expect(
      info?.downloadUrl,
      'https://github.com/Sxuan-Coder/open-apex-drama/releases/latest',
    );
  });

  test('API 失败时从 updates.json 兜底并拼出下载地址', () async {
    server.listen((HttpRequest request) {
      if (request.uri.path == '/latest') {
        request.response.statusCode = HttpStatus.internalServerError;
        request.response.close();
        return;
      }
      final String body = jsonEncode(<String, dynamic>{
        '1.5.1': <String, dynamic>{'date': '2026-11-19', 'notes': '## 国内镜像兜底'},
        '1.5.0': <String, dynamic>{'date': '2026-11-18', 'notes': 'old'},
      });
      request.response
        ..statusCode = HttpStatus.ok
        ..headers.contentType = ContentType.json
        ..write(body);
      request.response.close();
    });

    final UpdateInfo? info = await UpdateService.check(
      '1.5.0',
      useCache: false,
      apiUrl: '$base/latest',
      manifestUrls: <String>['$base/updates.json'],
    );

    expect(info, isNotNull);
    expect(info!.version, '1.5.1');
    expect(info.notes, '## 国内镜像兜底');
    expect(
      info.downloadUrl,
      UpdateManifest.assetUrl(
        owner: 'Sxuan-Coder',
        repo: 'open-apex-drama',
        version: '1.5.1',
        target: UpdateTarget.current(
          isWindows: Platform.isWindows,
          isMacos: Platform.isMacOS,
          isLinux: Platform.isLinux,
          isIos: Platform.isIOS,
        ),
      ),
    );
  });

  test('清单兜底时按 Linux 命名拼出 tar.gz 地址', () async {
    server.listen((HttpRequest request) {
      if (request.uri.path == '/latest') {
        request.response.statusCode = HttpStatus.internalServerError;
        request.response.close();
        return;
      }
      final String body = jsonEncode(<String, dynamic>{
        '1.5.1': <String, dynamic>{'date': '2026-11-19', 'notes': 'linux'},
      });
      request.response
        ..statusCode = HttpStatus.ok
        ..headers.contentType = ContentType.json
        ..write(body);
      request.response.close();
    });

    final UpdateInfo? info = await UpdateService.check(
      '1.5.0',
      useCache: false,
      apiUrl: '$base/latest',
      manifestUrls: <String>['$base/updates.json'],
      targetOverride: UpdateTarget.linux,
    );

    expect(
      info?.downloadUrl,
      'https://github.com/Sxuan-Coder/open-apex-drama/releases/download/v1.5.1/'
      'ApexDrama-1.5.1-linux-x64.tar.gz',
    );
  });

  test('清单可达但已是最新时返回 null，不抛限流错误', () async {
    server.listen((HttpRequest request) {
      if (request.uri.path == '/latest') {
        request.response.statusCode = HttpStatus.forbidden;
        request.response.close();
        return;
      }
      final String body = jsonEncode(<String, dynamic>{
        '1.5.0': <String, dynamic>{'notes': 'same'},
      });
      request.response
        ..statusCode = HttpStatus.ok
        ..write(body);
      request.response.close();
    });

    final UpdateInfo? info = await UpdateService.check(
      '1.5.0',
      useCache: false,
      apiUrl: '$base/latest',
      manifestUrls: <String>['$base/updates.json'],
    );

    expect(info, isNull);
  });

  test('高版本写下的「已是最新」缓存不会短路低版本的检查', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'update.checkedAt': DateTime.now().millisecondsSinceEpoch,
      'update.version': '1.5.0',
    });
    server.listen((HttpRequest request) {
      final String body = jsonEncode(<String, dynamic>{
        'tag_name': 'v1.5.0',
        'body': 'notes',
        'published_at': '2026-11-18T06:55:11Z',
        'assets': <Map<String, String>>[
          <String, String>{
            'name': 'ApexDrama-v1.5.0-arm64-v8a.apk',
            'browser_download_url': 'https://example.com/a.apk',
          },
          <String, String>{
            'name': 'ApexDrama-1.5.0-windows-x64-setup.exe',
            'browser_download_url': 'https://example.com/setup.exe',
          },
        ],
      });
      request.response
        ..statusCode = HttpStatus.ok
        ..write(body);
      request.response.close();
    });

    // 1.4.0 不应被 1.5.0 写下的「已是最新」标记挡住，应重新检查并
    // 发现 1.5.0。
    final UpdateInfo? info = await UpdateService.check(
      '1.4.0',
      apiUrl: '$base/latest',
      manifestUrls: <String>['$base/updates.json'],
    );
    expect(info?.version, '1.5.0');
  });

  group('下载地址白名单', () {
    Map<String, dynamic> asset(
      String name,
      String url, {
      String digest = apkDigest,
    }) => <String, dynamic>{
      'name': name,
      'browser_download_url': url,
      'digest': digest,
    };

    Future<UpdateInfo?> checkAssets(List<Map<String, dynamic>> assets) {
      server.listen((HttpRequest request) {
        final String body = jsonEncode(<String, dynamic>{
          'tag_name': 'v1.5.1',
          'body': 'notes',
          'assets': assets,
        });
        request.response
          ..statusCode = HttpStatus.ok
          ..write(body);
        request.response.close();
      });
      return UpdateService.check(
        '1.5.0',
        useCache: false,
        apiUrl: '$base/latest',
        manifestUrls: <String>['$base/updates.json'],
        targetOverride: UpdateTarget.android,
      );
    }

    test('资产地址不在本仓库该版本的 Release 路径下时回退发布页', () async {
      final UpdateInfo? info = await checkAssets(<Map<String, dynamic>>[
        asset('ApexDrama-v1.5.1-arm64-v8a.apk', 'https://example.com/a.apk'),
      ]);
      expect(info?.downloadUrl, releasePage);
      // 发布页不是安装包，不能带着别处的摘要去当校验依据。
      expect(info?.sha256, isNull);
    });

    test('别的仓库、别的版本、明文 http、别的 Release 分支都不认', () async {
      const String name = 'ApexDrama-v1.5.1-arm64-v8a.apk';
      // 同一个服务端只能挂一次监听：每次请求回当前这一条地址。
      String current = '';
      server.listen((HttpRequest request) {
        final String body = jsonEncode(<String, dynamic>{
          'tag_name': 'v1.5.1',
          'body': 'notes',
          'assets': <Map<String, dynamic>>[asset(name, current)],
        });
        request.response
          ..statusCode = HttpStatus.ok
          ..write(body);
        request.response.close();
      });
      for (final String bad in <String>[
        gh('v1.5.1', name).replaceFirst('open-apex-drama', 'attacker-repo'),
        gh('v1.5.0', name),
        gh('v1.5.1', name).replaceFirst('https://', 'http://'),
        'https://github.com/Sxuan-Coder/open-apex-drama/archive/refs/tags/v1.5.1.zip',
        'https://gh-proxy.com/${gh('v1.5.1', name)}',
      ]) {
        current = bad;
        final UpdateInfo? info = await UpdateService.check(
          '1.5.0',
          useCache: false,
          apiUrl: '$base/latest',
          manifestUrls: <String>['$base/updates.json'],
          targetOverride: UpdateTarget.android,
        );
        expect(info?.downloadUrl, releasePage, reason: bad);
        expect(info?.sha256, isNull, reason: bad);
      }
    });

    test('缓存里的 downloadUrl 不合规时不吃缓存，重新检查', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'update.checkedAt': DateTime.now().millisecondsSinceEpoch,
        'update.version': '1.5.1',
        'update.downloadUrl':
            'https://evil.example/foo/bar/releases/download/v1.5.1/'
                'ApexDrama-v1.5.1-arm64-v8a.apk',
        'update.notes': 'cached',
      });
      final String url = gh('v1.5.1', 'ApexDrama-v1.5.1-arm64-v8a.apk');
      server.listen((HttpRequest request) {
        final String body = jsonEncode(<String, dynamic>{
          'tag_name': 'v1.5.1',
          'body': 'fresh',
          'assets': <Map<String, dynamic>>[
            asset('ApexDrama-v1.5.1-arm64-v8a.apk', url),
          ],
        });
        request.response
          ..statusCode = HttpStatus.ok
          ..write(body);
        request.response.close();
      });
      final UpdateInfo? info = await UpdateService.check(
        '1.5.0',
        apiUrl: '$base/latest',
        manifestUrls: <String>['$base/updates.json'],
        targetOverride: UpdateTarget.android,
      );
      expect(info?.downloadUrl, url);
    });

    test('digest 随更新信息写进缓存，窗口内复用', () async {
      final String url = gh('v1.5.1', 'ApexDrama-v1.5.1-arm64-v8a.apk');
      final UpdateInfo? first = await checkAssets(<Map<String, dynamic>>[
        asset('ApexDrama-v1.5.1-arm64-v8a.apk', url),
      ]);
      expect(first?.downloadUrl, url);
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('update.sha256'), apkDigest.substring(7));

      // 服务端关掉后仍能拿到同一份结果，说明走的是缓存，且摘要没丢。
      await server.close(force: true);
      final UpdateInfo? cached = await UpdateService.check(
        '1.5.0',
        apiUrl: '$base/latest',
        manifestUrls: <String>['$base/updates.json'],
        targetOverride: UpdateTarget.android,
      );
      expect(cached?.downloadUrl, url);
      expect(cached?.sha256, apkDigest.substring(7));
    });

    test('清单里的 downloads 指向别处时忽略，按命名规则拼装', () async {
      server.listen((HttpRequest request) {
        if (request.uri.path == '/latest') {
          request.response.statusCode = HttpStatus.forbidden;
          request.response.close();
          return;
        }
        final String body = jsonEncode(<String, dynamic>{
          '1.5.1': <String, dynamic>{
            'date': '2026-11-19',
            'notes': 'manifest',
            'downloads': <String, String>{
              'linux-x64': 'https://attacker.example/ApexDrama-1.5.1-linux-x64.tar.gz',
            },
          },
        });
        request.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType.json
          ..write(body);
        request.response.close();
      });
      final UpdateInfo? info = await UpdateService.check(
        '1.5.0',
        useCache: false,
        apiUrl: '$base/latest',
        manifestUrls: <String>['$base/updates.json'],
        targetOverride: UpdateTarget.linux,
      );
      expect(
        info?.downloadUrl,
        gh('v1.5.1', 'ApexDrama-1.5.1-linux-x64.tar.gz'),
      );
      // 清单没有摘要：这条路径只能靠下载器的两家一致来把关。
      expect(info?.sha256, isNull);
    });

    test('清单里的 downloads 是本仓库该版本资产时沿用', () async {
      final String url = gh('v1.5.1', 'ApexDrama-1.5.1-linux-x64.tar.gz');
      server.listen((HttpRequest request) {
        if (request.uri.path == '/latest') {
          request.response.statusCode = HttpStatus.forbidden;
          request.response.close();
          return;
        }
        final String body = jsonEncode(<String, dynamic>{
          '1.5.1': <String, dynamic>{
            'date': '2026-11-19',
            'notes': 'manifest',
            'downloads': <String, String>{'linux-x64': url},
          },
        });
        request.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType.json
          ..write(body);
        request.response.close();
      });
      final UpdateInfo? info = await UpdateService.check(
        '1.5.0',
        useCache: false,
        apiUrl: '$base/latest',
        manifestUrls: <String>['$base/updates.json'],
        targetOverride: UpdateTarget.linux,
      );
      expect(info?.downloadUrl, url);
    });
  });

  test('API 与清单都失败时抛出 UpdateException', () async {
    server.listen((HttpRequest request) {
      request.response.statusCode = HttpStatus.internalServerError;
      request.response.close();
    });

    await expectLater(
      UpdateService.check(
        '1.5.0',
        useCache: false,
        apiUrl: '$base/latest',
        manifestUrls: <String>['$base/updates.json'],
      ),
      throwsA(isA<UpdateException>()),
    );
  });

  group('预发布通道', () {
    Map<String, dynamic> release(
      String tag, {
      bool prerelease = false,
      String body = 'notes',
    }) => <String, dynamic>{
      'tag_name': tag,
      'prerelease': prerelease,
      'body': body,
      'published_at': '2026-12-09T00:00:00Z',
      'assets': <Map<String, String>>[
        <String, String>{
          'name': 'ApexDrama-v${tag.replaceFirst('v', '')}-arm64-v8a.apk',
          'browser_download_url': gh(
            tag,
            'ApexDrama-v${tag.replaceFirst('v', '')}-arm64-v8a.apk',
          ),
          'digest': apkDigest,
        },
      ],
    };

    test('列表乱序时挑版本号最大的条目并标记 isPrerelease', () async {
      server.listen((HttpRequest request) {
        expect(request.uri.path, '/releases');
        final String body = jsonEncode(<dynamic>[
          release('v1.8.2'),
          release('v1.8.3', prerelease: true, body: '## 尝鲜'),
          release('v1.8.1'),
        ]);
        request.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType.json
          ..write(body);
        request.response.close();
      });

      final UpdateInfo? info = await UpdateService.check(
        '1.8.0',
        useCache: false,
        apiUrl: '$base/latest',
        releasesUrl: '$base/releases',
        manifestUrls: <String>['$base/updates.json'],
        channel: UpdateChannel.prerelease,
        targetOverride: UpdateTarget.android,
      );

      expect(info, isNotNull);
      expect(info!.version, '1.8.3');
      expect(info.isPrerelease, isTrue);
      expect(info.notes, '## 尝鲜');
      // 列表接口的资产同样带 digest。
      expect(
        info.downloadUrl,
        gh('v1.8.3', 'ApexDrama-v1.8.3-arm64-v8a.apk'),
      );
      expect(info.sha256, apkDigest.substring(7));
    });

    test('最大版本不比当前新时返回 null', () async {
      server.listen((HttpRequest request) {
        final String body = jsonEncode(<dynamic>[release('v1.8.0')]);
        request.response
          ..statusCode = HttpStatus.ok
          ..write(body);
        request.response.close();
      });

      final UpdateInfo? info = await UpdateService.check(
        '1.8.0',
        useCache: false,
        apiUrl: '$base/latest',
        releasesUrl: '$base/releases',
        manifestUrls: <String>['$base/updates.json'],
        channel: UpdateChannel.prerelease,
      );
      expect(info, isNull);
    });

    test('列表 API 失败时回落稳定清单路径', () async {
      server.listen((HttpRequest request) {
        if (request.uri.path == '/releases') {
          request.response.statusCode = HttpStatus.internalServerError;
          request.response.close();
          return;
        }
        final String body = jsonEncode(<String, dynamic>{
          '1.8.2': <String, dynamic>{'date': '2026-12-06', 'notes': 'stable'},
        });
        request.response
          ..statusCode = HttpStatus.ok
          ..write(body);
        request.response.close();
      });

      final UpdateInfo? info = await UpdateService.check(
        '1.8.0',
        useCache: false,
        apiUrl: '$base/latest',
        releasesUrl: '$base/releases',
        manifestUrls: <String>['$base/updates.json'],
        channel: UpdateChannel.prerelease,
      );

      expect(info, isNotNull);
      expect(info!.version, '1.8.2');
      expect(info.isPrerelease, isFalse);
    });

    test('预发布通道与稳定通道缓存互不串味', () async {
      // 预发布通道先查到 1.8.3 写缓存；随后稳定通道同窗口内检查，
      // 不能命中预发布缓存误报 1.8.3。
      server.listen((HttpRequest request) {
        if (request.uri.path == '/releases') {
          final String body = jsonEncode(<dynamic>[
            release('v1.8.3', prerelease: true),
          ]);
          request.response
            ..statusCode = HttpStatus.ok
            ..write(body);
          request.response.close();
          return;
        }
        request.response.statusCode = HttpStatus.internalServerError;
        request.response.close();
      });

      final UpdateInfo? pre = await UpdateService.check(
        '1.8.0',
        apiUrl: '$base/latest',
        releasesUrl: '$base/releases',
        manifestUrls: <String>['$base/updates.json'],
        channel: UpdateChannel.prerelease,
      );
      expect(pre?.version, '1.8.3');

      await expectLater(
        UpdateService.check(
          '1.8.0',
          apiUrl: '$base/latest',
          manifestUrls: <String>['$base/updates.json'],
          channel: UpdateChannel.stable,
        ),
        throwsA(isA<UpdateException>()),
      );
    });

    test('列表为空时回落稳定清单路径', () async {
      server.listen((HttpRequest request) {
        if (request.uri.path == '/releases') {
          request.response
            ..statusCode = HttpStatus.ok
            ..write('[]');
          request.response.close();
          return;
        }
        final String body = jsonEncode(<String, dynamic>{
          '1.8.2': <String, dynamic>{'date': '2026-12-06', 'notes': 'stable'},
        });
        request.response
          ..statusCode = HttpStatus.ok
          ..write(body);
        request.response.close();
      });

      final UpdateInfo? info = await UpdateService.check(
        '1.8.0',
        useCache: false,
        apiUrl: '$base/latest',
        releasesUrl: '$base/releases',
        manifestUrls: <String>['$base/updates.json'],
        channel: UpdateChannel.prerelease,
      );
      expect(info?.version, '1.8.2');
    });

    test('资产不匹配回退到该预发布版本自己的 Release 页而不是 latest', () async {
      server.listen((HttpRequest request) {
        final Map<String, dynamic> entry = release('v1.8.3', prerelease: true);
        entry['assets'] = <dynamic>[];
        final String body = jsonEncode(<dynamic>[entry]);
        request.response
          ..statusCode = HttpStatus.ok
          ..write(body);
        request.response.close();
      });

      final UpdateInfo? info = await UpdateService.check(
        '1.8.0',
        useCache: false,
        apiUrl: '$base/latest',
        releasesUrl: '$base/releases',
        manifestUrls: <String>['$base/updates.json'],
        channel: UpdateChannel.prerelease,
      );
      expect(
        info?.downloadUrl,
        'https://github.com/Sxuan-Coder/open-apex-drama/releases/tag/v1.8.3',
      );
    });

    test('tag 非纯数字版本的条目不参与挑选', () async {
      server.listen((HttpRequest request) {
        final String body = jsonEncode(<dynamic>[
          release('v1.8.2'),
          release('nightly-20261209', prerelease: true),
        ]);
        request.response
          ..statusCode = HttpStatus.ok
          ..write(body);
        request.response.close();
      });

      final UpdateInfo? info = await UpdateService.check(
        '1.8.0',
        useCache: false,
        apiUrl: '$base/latest',
        releasesUrl: '$base/releases',
        manifestUrls: <String>['$base/updates.json'],
        channel: UpdateChannel.prerelease,
      );
      expect(info?.version, '1.8.2');
    });
  });

  group('macOS 资产筛选', () {
    const String releasePage =
        'https://github.com/Sxuan-Coder/open-apex-drama/releases/latest';

    Map<String, String> asset(String name) => <String, String>{
      'name': name,
      'browser_download_url': 'https://example.com/$name',
    };

    test('优先挑名称含 macos 的 zip', () {
      final String url = UpdateService.pickMacosAssetUrlForTest(<dynamic>[
        asset('ApexDrama-1.6.1-windows-x64.zip'),
        asset('ApexDrama-1.6.1-macos-universal.zip'),
        asset('ApexDrama-v1.6.1-arm64-v8a.apk'),
      ]);
      expect(url, 'https://example.com/ApexDrama-1.6.1-macos-universal.zip');
    });

    test('只有 Windows zip 时回退 release 页面，不能把 Windows 包给 macOS', () {
      final String url = UpdateService.pickMacosAssetUrlForTest(<dynamic>[
        asset('ApexDrama-1.6.1-windows-x64.zip'),
        asset('ApexDrama-v1.6.1-arm64-v8a.apk'),
      ]);
      expect(url, releasePage);
    });

    test('没有 zip 时回退 release 页面', () {
      final String url = UpdateService.pickMacosAssetUrlForTest(<dynamic>[
        asset('ApexDrama-v1.6.1-arm64-v8a.apk'),
      ]);
      expect(url, releasePage);
    });
  });

  group('iOS 资产筛选', () {
    const String releasePage =
        'https://github.com/Sxuan-Coder/open-apex-drama/releases/latest';

    Map<String, String> asset(String name) => <String, String>{
      'name': name,
      'browser_download_url': 'https://example.com/$name',
    };

    test('优先挑名称含 ios 的 ipa', () {
      final String url = UpdateService.pickIosAssetUrlForTest(<dynamic>[
        asset('ApexDrama-v1.6.1-arm64-v8a.apk'),
        asset('ApexDrama-1.6.1-macos-universal.zip'),
        asset('ApexDrama-1.6.1_ios_unsigned.ipa'),
      ]);
      expect(url, 'https://example.com/ApexDrama-1.6.1_ios_unsigned.ipa');
    });

    test('只有 APK 时回退 release 页面，不能把 APK 给 iOS', () {
      final String url = UpdateService.pickIosAssetUrlForTest(<dynamic>[
        asset('ApexDrama-v1.6.1-arm64-v8a.apk'),
        asset('ApexDrama-1.6.1-windows-x64-setup.exe'),
      ]);
      expect(url, releasePage);
    });
  });

  group('Windows 资产筛选', () {
    Map<String, String> asset(String name) => <String, String>{
      'name': name,
      'browser_download_url': 'https://example.com/$name',
    };

    test('zip 在前也优先挑 setup.exe 安装器', () {
      final String url = UpdateService.pickWindowsAssetUrlForTest(<dynamic>[
        asset('ApexDrama-1.6.1-windows-x64.zip'),
        asset('ApexDrama-1.6.1-windows-x64-setup.exe'),
      ]);
      expect(
        url,
        'https://example.com/ApexDrama-1.6.1-windows-x64-setup.exe',
      );
    });

    test('没有安装器时回退 windows-x64 便携 zip', () {
      final String url = UpdateService.pickWindowsAssetUrlForTest(<dynamic>[
        asset('ApexDrama-1.6.1-windows-x64.zip'),
        asset('ApexDrama-1.6.1-macos-universal.zip'),
      ]);
      expect(url, 'https://example.com/ApexDrama-1.6.1-windows-x64.zip');
    });
  });

  group('Android 资产筛选与 ABI', () {
    const String releasePage =
        'https://github.com/Sxuan-Coder/open-apex-drama/releases/latest';

    Map<String, String> asset(String name) => <String, String>{
      'name': name,
      'browser_download_url': 'https://example.com/$name',
    };

    test('arm64 设备优先 arm64 包', () {
      final String url = UpdateService.pickAndroidApkUrlForTest(<dynamic>[
        asset('ApexDrama-v1.6.1-armeabi-v7a.apk'),
        asset('ApexDrama-v1.6.1-arm64-v8a.apk'),
      ], abiToken: 'arm64-v8a');
      expect(url, 'https://example.com/ApexDrama-v1.6.1-arm64-v8a.apk');
    });

    test('arm64 设备没有 arm64 包时回退 armeabi 包（可兼容运行）', () {
      final String url = UpdateService.pickAndroidApkUrlForTest(<dynamic>[
        asset('ApexDrama-v1.6.1-armeabi-v7a.apk'),
      ], abiToken: 'arm64-v8a');
      expect(url, 'https://example.com/ApexDrama-v1.6.1-armeabi-v7a.apk');
    });

    test('armeabi 设备优先 armeabi 包', () {
      final String url = UpdateService.pickAndroidApkUrlForTest(<dynamic>[
        asset('ApexDrama-v1.6.1-arm64-v8a.apk'),
        asset('ApexDrama-v1.6.1-armeabi-v7a.apk'),
      ], abiToken: 'armeabi-v7a');
      expect(url, 'https://example.com/ApexDrama-v1.6.1-armeabi-v7a.apk');
    });

    test('armeabi 设备只有 arm64 包时回退 release 页面，绝不给装不上的包', () {
      final String url = UpdateService.pickAndroidApkUrlForTest(<dynamic>[
        asset('ApexDrama-v1.6.1-arm64-v8a.apk'),
      ], abiToken: 'armeabi-v7a');
      expect(url, releasePage);
    });

    test('ABI 未知时保持旧行为：优先 arm64', () {
      final String url = UpdateService.pickAndroidApkUrlForTest(<dynamic>[
        asset('ApexDrama-v1.6.1-armeabi-v7a.apk'),
        asset('ApexDrama-v1.6.1-arm64-v8a.apk'),
      ]);
      expect(url, 'https://example.com/ApexDrama-v1.6.1-arm64-v8a.apk');
    });
  });
}
