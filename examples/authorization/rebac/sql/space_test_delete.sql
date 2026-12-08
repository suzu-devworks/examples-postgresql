-- テストデータの削除
TRUNCATE TABLE app.entries,
app.space_members,
app.spaces,
app.tenants restart identity;
