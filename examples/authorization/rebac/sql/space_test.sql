-- 動的確認シナリオ（psql で実行）
-- テナントの登録（管理者作業なので所有者で実行）
SET ROLE app_owner;

INSERT INTO
  app.tenants (id, name)
VALUES
  ('aaaaaaaa-0000-0000-0000-000000000000', 'A'),
  ('bbbbbbbb-0000-0000-0000-000000000000', 'B'),
  ('cccccccc-0000-0000-0000-000000000000', 'C'),
  ('dddddddd-0000-0000-0000-000000000000', 'D');

RESET ROLE;

SET ROLE app_user;

-- 1) Aがスペースを作成（作成者は自動で admin ロールのメンバーになる）し、b=editor, c=viewer を追加
BEGIN;

SET
  local app.current_tenant_id = 'aaaaaaaa-0000-0000-0000-000000000000';

INSERT INTO
  app.spaces (id, name)
VALUES
  ('11111111-0000-0000-0000-000000000000', 'A-B連携');

INSERT INTO
  app.space_members (space_id, tenant_id, role)
VALUES
  ('11111111-0000-0000-0000-000000000000', 'bbbbbbbb-0000-0000-0000-000000000000', 'editor'),
  ('11111111-0000-0000-0000-000000000000', 'cccccccc-0000-0000-0000-000000000000', 'viewer');

INSERT INTO
  app.entries (id, space_id, title)
VALUES
  ('e0000001-0000-0000-0000-000000000000', '11111111-0000-0000-0000-000000000000', 'Aが作成したデータ');

COMMIT;

-- 2) B： 参照、修正・新規作成はできる / Aのデータは削除できない
BEGIN;

SET
  local app.current_tenant_id = 'bbbbbbbb-0000-0000-0000-000000000000';

SELECT
  'B select ' AS t,
  COUNT(*)
FROM
  app.entries;

-- 1件（更新される）
UPDATE app.entries
SET
  title = 'Bが修正'
WHERE
  id = 'e0000001-0000-0000-0000-000000000000';

INSERT INTO
  app.entries (id, space_id, title)
VALUES
  ('e0000002-0000-0000-0000-000000000000', '11111111-0000-0000-0000-000000000000', 'Bが作成');

-- 0件（削除されない）
DELETE FROM app.entries
WHERE
  id = 'e0000001-0000-0000-0000-000000000000';

COMMIT;

-- 3) B は space_id / created_by_tenant を変更できない（権限違反）
BEGIN;

SET
  local app.current_tenant_id = 'bbbbbbbb-0000-0000-0000-000000000000';

-- error（権限違反）
UPDATE app.entries
SET
  space_id = '22222222-0000-0000-0000-000000000000'
WHERE
  id = 'e0000002-0000-0000-0000-000000000000';

ROLLBACK;

BEGIN;

SET
  local app.current_tenant_id = 'bbbbbbbb-0000-0000-0000-000000000000';

-- error（権限違反）
UPDATE app.entries
SET
  created_by_tenant = 'aaaaaaaa-0000-0000-0000-000000000000'
WHERE
  id = 'e0000002-0000-0000-0000-000000000000';

ROLLBACK;

-- 4) B はスペースのメンバーを追加・削除できない（RLS違反）
BEGIN;

SET
  local app.current_tenant_id = 'bbbbbbbb-0000-0000-0000-000000000000';

INSERT INTO
  app.space_members (space_id, tenant_id, role)
VALUES
  ('11111111-0000-0000-0000-000000000000', 'dddddddd-0000-0000-0000-000000000000', 'viewer');

ROLLBACK;

BEGIN;

SET
  local app.current_tenant_id = 'bbbbbbbb-0000-0000-0000-000000000000';

DELETE FROM app.space_members
WHERE
  space_id = '11111111-0000-0000-0000-000000000000'
  AND tenant_id = 'cccccccc-0000-0000-0000-000000000000';

ROLLBACK;

-- 5) C は参照のみ。更新は０件、作成はRLS違反
BEGIN;

SET
  local app.current_tenant_id = 'cccccccc-0000-0000-0000-000000000000';

SELECT
  'C select ' AS t,
  COUNT(*)
FROM
  app.entries;

-- 0件（更新されない）
UPDATE app.entries
SET
  title = 'Cが修正'
WHERE
  id = 'e0000001-0000-0000-0000-000000000000';

INSERT INTO
  app.entries (id, space_id, title)
VALUES
  ('e0000003-0000-0000-0000-000000000000', '11111111-0000-0000-0000-000000000000', 'Cが作成');

ROLLBACK;

-- 6) D： 何も見えない（スペースもメンバーもデータも0件）
BEGIN;

SET
  local app.current_tenant_id = 'dddddddd-0000-0000-0000-000000000000';

SELECT
  'D spaces ' AS t,
  COUNT(*)
FROM
  app.spaces
UNION ALL
SELECT
  'D members ',
  COUNT(*)
FROM
  app.space_members
UNION ALL
SELECT
  'D entries ',
  COUNT(*)
FROM
  app.entries;

COMMIT;

-- 7) テナント未設定： 何も見えない
SELECT
  'no tenant' AS t,
  COUNT(*)
FROM
  app.entries;

-- 8) A は自分のデータを削除できる、B作成分は削除できない
BEGIN;

SET
  local app.current_tenant_id = 'aaaaaaaa-0000-0000-0000-000000000000';

SELECT
  'A before delete ' AS t,
  title,
  updated_by_tenant
FROM
  app.entries
ORDER BY
  created_at;

-- 0件（削除されない）
DELETE FROM app.entries
WHERE
  title = 'Bが作成';

-- 1件（削除される）
DELETE FROM app.entries
WHERE
  id = 'e0000001-0000-0000-0000-000000000000';

COMMIT;

-- 9) A が C を脱退させると、C　からは見えなくなる
BEGIN;

SET
  local app.current_tenant_id = 'aaaaaaaa-0000-0000-0000-000000000000';

-- 1件（更新される）
UPDATE app.space_members
SET
  status = 'left',
  updated_at = NOW()
WHERE
  tenant_id = 'cccccccc-0000-0000-0000-000000000000';

COMMIT;

BEGIN;

SET
  local app.current_tenant_id = 'cccccccc-0000-0000-0000-000000000000';

SELECT
  'C after left' AS t,
  COUNT(*)
FROM
  app.entries;

COMMIT;

-- 10) 最後の admin は脱退できない（現在 admin は A のみ）
BEGIN;

SET
  local app.current_tenant_id = 'aaaaaaaa-0000-0000-0000-000000000000';

-- error（最後の admin は脱退できない）
UPDATE app.space_members
SET
  status = 'left'
WHERE
  tenant_id = 'aaaaaaaa-0000-0000-0000-000000000000';

ROLLBACK;

-- 11) 準備： A がデータを作成。C をeditorとして復帰させ、C もデータ作成
BEGIN;

SET
  local app.current_tenant_id = 'aaaaaaaa-0000-0000-0000-000000000000';

INSERT INTO
  app.entries (id, space_id, title)
VALUES
  ('e0000004-0000-0000-0000-000000000000', '11111111-0000-0000-0000-000000000000', 'Aが作成2');

-- 1件（更新される）
UPDATE app.space_members
SET ROLE = 'editor',
status = 'active',
updated_at = NOW()
WHERE
  tenant_id = 'cccccccc-0000-0000-0000-000000000000';

COMMIT;

BEGIN;

SET
  local app.current_tenant_id = 'cccccccc-0000-0000-0000-000000000000';

INSERT INTO
  app.entries (id, space_id, title)
VALUES
  ('e0000005-0000-0000-0000-000000000000', '11111111-0000-0000-0000-000000000000', 'Cが作成');

COMMIT;

-- 12) 管理者の移譲： A が　B を admin にしてから脱退する。
BEGIN;

SET
  local app.current_tenant_id = 'aaaaaaaa-0000-0000-0000-000000000000';

-- 1件（更新される）
UPDATE app.space_members
SET ROLE = 'admin',
updated_at = NOW()
WHERE
  tenant_id = 'bbbbbbbb-0000-0000-0000-000000000000';

-- 1件（更新される）
UPDATE app.space_members
SET
  status = 'left',
  updated_at = NOW()
WHERE
  tenant_id = 'aaaaaaaa-0000-0000-0000-000000000000';

COMMIT;

-- 13) 孤立データの削除
BEGIN;

SET
  local app.current_tenant_id = 'cccccccc-0000-0000-0000-000000000000';

-- C(editor)： 0件（削除されない）
DELETE FROM app.entries
WHERE
  id = 'e0000004-0000-0000-0000-000000000000';

COMMIT;

BEGIN;

SET
  local app.current_tenant_id = 'bbbbbbbb-0000-0000-0000-000000000000';

-- B(admin)： 作成者Cが在籍中なので0件（削除されない）
DELETE FROM app.entries
WHERE
  id = 'e0000004-0000-0000-0000-000000000000';

-- B(admin)： 孤立データなので1件
DELETE FROM app.entries
WHERE
  id = 'e0000004-0000-0000-0000-000000000000';

COMMIT;
