DELETE FROM runtime_ownership
WHERE resource_kind = 'route_group'
  AND resource_key IN ('adminInvitesPage', 'adminUpdateInviteConfig');

DROP INDEX IF EXISTS ix_beta_invite_requests_created;
DROP INDEX IF EXISTS ix_beta_invite_requests_status_created;
DROP TABLE IF EXISTS beta_invite_requests;
DROP TABLE IF EXISTS beta_invite_config;
