import 'package:flutter_test/flutter_test.dart';
import 'package:slowlight/services/api/access_token_api.dart';

void main() {
  Map<String, dynamic> token({String? expiry, String? revoked, String? lastUsed}) => {
    'id': 1, 'name': 'Agent', 'scopes': ['tasks:read', 'review:read'],
    'created_at': '2026-12-07T01:30:00Z',
    'expires_at': expiry, 'revoked_at': revoked, 'last_used_at': lastUsed,
    'token': 'sl_int_demo_not_a_real_secret',
  };

  test('permanent, expired and revoked metadata remain distinct', () {
    expect(AccessTokenMetadata.fromJson(token()).status, '有效');
    expect(AccessTokenMetadata.fromJson(token(expiry: '2000-01-01T00:00:00Z')).status, '已到期');
    expect(AccessTokenMetadata.fromJson(token(revoked: '2026-01-01T00:00:00Z')).status, '已撤销');
    expect(AccessTokenMetadata.fromJson(token()).expiresAt, isNull);
    expect(AccessTokenMetadata.fromJson(token()).createdAt, DateTime.utc(2026,12,7,1,30));
    expect(AccessTokenMetadata.fromJson(token(lastUsed: '2026-01-01T00:00:00Z')).lastUsedAt,
      DateTime.utc(2026,1,1));
  });

  test('missing or malformed metadata cannot appear as a permanent token', () {
    expect(() => AccessTokenMetadata.fromJson(token()..remove('created_at')), throwsFormatException);
    expect(() => AccessTokenMetadata.fromJson({...token(), 'created_at': 'invalid'}), throwsFormatException);
    final missing = token()..remove('expires_at');
    expect(() => AccessTokenMetadata.fromJson(missing), throwsFormatException);
    expect(() => AccessTokenMetadata.fromJson(token(expiry: 'not-a-date')), throwsFormatException);
    expect(() => AccessTokenMetadata.fromJson({...token(), 'id': 0}), throwsFormatException);
    expect(() => AccessTokenMetadata.fromJson({...token(), 'scopes': [1]}), throwsFormatException);
    expect(() => AccessTokenMetadata.fromJson({...token(), 'issue_request_id': 'bad'}), throwsFormatException);
    const id = '12345678-1234-4234-8234-123456789abc';
    expect(AccessTokenMetadata.fromJson({...token(), 'issue_request_id': id}).issueRequestId, id);
  });
}
