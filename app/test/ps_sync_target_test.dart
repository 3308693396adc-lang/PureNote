import 'package:flutter_test/flutter_test.dart';
import 'package:recording/sync/tsnet_models.dart';
import 'package:recording/cloud/cloudglass_bridge.dart';

void main() {
  test('PS-BUG-001 active mount takes priority over a failed global probe', () {
    final drive = CloudGlassMountedDrive.fromJson({
      'mount_path': '/gdrive',
      'kind': 'gdrive',
      'status': 'work',
    });
    final status = CloudGlassStatus(
      reachable: true,
      baseUrl: 'http://localhost',
      googleDriveReachable: false,
      mountedDrives: [drive],
    );
    expect(
      status.evaluateStorageForRoot('/gdrive/Pure Series/PureNote').hasIssue,
      isFalse,
    );
    expect(status.noteDrives.single.noteRoot, '/gdrive/Pure Series/PureNote');
    final missing = status.evaluateStorageForRoot('/gdrive-2/Pure Series/PureNote');
    expect(missing.hasIssue, isTrue);
    expect(missing.needsVpn, isFalse);
    expect(missing.message, contains('/gdrive-2'));
    final standby = CloudGlassStatus(
      reachable: true,
      baseUrl: 'http://localhost',
      standbyDrives: const ['/gdrive'],
      mountedDrives: [
        drive,
        CloudGlassMountedDrive.fromJson({
          'mount_path': '/work',
          'kind': 'quark',
          'status': 'work',
        }),
      ],
    );
    expect(standby.noteDrives.single.noteRoot, '/work/Pure Series/PureNote');
    expect(standby.evaluateStorageForRoot(drive.noteRoot).needsVpn, isTrue);
  });

  test('PS-BUG-001 account comes from the current node, never a peer', () {
    expect(
      TsnetNodeStatus.fromJson({'loginName': ' user@example.test '}).loginName,
      'user@example.test',
    );
    expect(
      TsnetNodeStatus.fromJson({'selfDnsName': 'test.ts.net'}).loginName,
      isEmpty,
    );
  });
}
