-- Register the News Filter public API routes in the runtime ownership registry.
INSERT INTO runtime_ownership (
    resource_kind, resource_key, active_owner, active_version, updated_by, reason
) VALUES
    ('route_group', 'getNewsFilter', 'rust', 1, 'migration:20261128000000', 'Load current News filter preference'),
    ('route_group', 'updateNewsFilter', 'rust', 1, 'migration:20261128000000', 'Save News filter preference'),
    ('route_group', 'listFilterNews', 'rust', 1, 'migration:20261128000000', 'List News items with filter status'),
    ('route_group', 'previewNewsFilter', 'rust', 1, 'migration:20261128000000', 'Preview draft News filter')
ON CONFLICT (resource_kind, resource_key) DO NOTHING;
