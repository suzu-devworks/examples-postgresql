-- ============================================================
-- テナント間データ共有 ReBAC（親オブジェクトによる権限継承）サンプル実装
-- PostgreSQL 16+ / 行レベルセキュリティ (RLS)
-- # 本システムでは権限継承の親オブジェクトを「スペース(space)」と呼ぶ
-- ============================================================
-- ---------- DBロール ----------
-- ※ admin/editor/viewer は「アプリケーションロール」で別物
-- app_owner : テーブル・関数の所有者（マイグレーション用）。RLSの対象外
-- app_user : アプリケーション用ロール。RLSが必ず効く。
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'app_owner') THEN
    CREATE ROLE app_owner nologin;
  END IF;
END
$$;

-- CREATE ROLE app_user login password '...';
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'app_user') THEN
    CREATE ROLE app_user login;
  END IF;
END
$$;

CREATE SCHEMA app AUTHORIZATION app_owner;

SET ROLE app_owner;

-- ---------- 現在のテナント ----------
-- アプリはトランザクション開始じに　SET LOCAL app.tenant_id = '<テナントID>'; を実行する
-- 未設定なら NULL を返し、全ポリシーが偽になる（何も見えない）。
CREATE FUNCTION app.get_current_tenant_id () returns UUID language sql stable AS $$
  SELECT nullif(current_setting('app.current_tenant_id', true), '')::uuid;
$$;

-- ---------- テーブル ----------
CREATE TABLE app.tenants (id UUID PRIMARY KEY DEFAULT GEN_RANDOM_UUID(), name TEXT NOT NULL);

CREATE TABLE app.spaces (
  id UUID PRIMARY KEY DEFAULT GEN_RANDOM_UUID(),
  name TEXT NOT NULL,
  created_by UUID NOT NULL DEFAULT app.get_current_tenant_id () REFERENCES app.tenants (id),
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE app.role_permissions (
  role TEXT NOT NULL,
  permission TEXT NOT NULL, -- read /create / update / manage_members
  PRIMARY KEY (role, permission)
);

CREATE TABLE app.space_members (
  space_id UUID NOT NULL REFERENCES app.spaces (id),
  tenant_id UUID NOT NULL REFERENCES app.tenants (id),
  role TEXT NOT NULL,
  status TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('invited', 'active', 'left')),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  PRIMARY KEY (space_id, tenant_id)
);

CREATE INDEX ON app.space_members (tenant_id, status);

CREATE TABLE app.entries (
  id UUID PRIMARY KEY DEFAULT GEN_RANDOM_UUID(),
  space_id UUID NOT NULL REFERENCES app.spaces (id),
  created_by_tenant UUID NOT NULL DEFAULT app.get_current_tenant_id () REFERENCES app.tenants (id),
  updated_by_tenant UUID,
  title TEXT NOT NULL,
  payload JSONB NOT NULL DEFAULT '{}'::JSONB,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX ON app.entries (space_id, updated_at DESC);

INSERT INTO
  app.role_permissions (role, permission)
VALUES
  ('admin', 'read'),
  ('admin', 'create'),
  ('admin', 'update'),
  ('admin', 'manage_members'),
  ('editor', 'read'),
  ('editor', 'create'),
  ('editor', 'update'),
  ('viewer', 'read'),
  -- 作成者以外による削除の範囲（ビジネス要件で選択する。どちらか一方を admin に付与）
  --  delete_orphaned: 孤立データ（作者が有効なメンバー出ないデータ）だけ削除できる
  --  delete_any: スペース内の全データを削除できる
  ('admin', 'delete_orphaned');

-- ---------- ポリシー判定点(RDP): 認可判定はこの関数に一元化 ----------
-- 現在のテナントが指定権限のスペースIDの集合を返す。
-- SECURITY DEFINER： space_members のRLSを経由せずに引くため（循環回避）.
-- 将来、親子、移譲などの経路はここに UNION で足す。
CREATE FUNCTION app.find_permitted_space_ids (perm TEXT) returns setof UUID language sql stable security definer rows 10
SET
  search_path = pg_temp,
  app AS $$
  SELECT sm.space_id
  FROM app.space_members AS sm
  INNER JOIN app.role_permissions AS rp ON rp.role = sm.role
  WHERE sm.tenant_id = app.get_current_tenant_id()
  AND sm.status = 'active'
  AND rp.permission = perm;
$$;

-- ---------- トリガー ----------
-- スペース作成者を自動で admin メンバーにする
CREATE FUNCTION app.add_space_creator_as_admin () returns trigger language plpgsql security definer
SET
  search_path = pg_temp,
  app AS $$
BEGIN
  INSERT INTO app.space_members (space_id, tenant_id, role)
  VALUES (NEW.id, NEW.created_by, 'admin');
  RETURN NEW;
END $$;

CREATE TRIGGER spaces_add_creator_as_admin
AFTER INSERT ON app.spaces FOR EACH ROW
EXECUTE FUNCTION app.add_space_creator_as_admin ();

-- 有効な admin が0人になる変更を拒否する（最後の admin の降格・退会を防ぐ）
-- 同時実行対策：スペースの行をロックしてから数えるため、同じスペースへの変更は順番に処理される。
-- ※ READ COMMITED (PostgreSQLの規定)を前提とする。REPEATABLE READ 以上では、
--   ロック取得後も古いスナップショットで数えるのため、この方法では防げない。
CREATE FUNCTION app.ensure_space_has_admin () returns trigger language plpgsql security definer
SET
  search_path = pg_temp,
  app AS $$
BEGIN
  PERFORM 1 FROM app.spaces WHERE id = OLD.space_id FOR UPDATE;
  IF NOT EXISTS(SELECT 1 FROM app.space_members
                WHERE space_id = OLD.space_id
                AND role = 'admin' AND status = 'active') THEN
    RAISE EXCEPTION 'スペース % の有効な admin が0人になる変更はできません', OLD.space_id
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NULL;
END $$;

CREATE TRIGGER space_members_ensure_admin
AFTER UPDATE OR DELETE ON app.space_members FOR EACH ROW WHEN (
  old.role = 'admin'
  AND old.status = 'active'
)
EXECUTE FUNCTION app.ensure_space_has_admin ();

-- 更新者・更新日時を自動記録
CREATE FUNCTION app.set_entry_update_info () returns trigger language plpgsql AS $$
BEGIN
  NEW.updated_by_tenant := app.get_current_tenant_id();
  NEW.updated_at := now();
  RETURN NEW;
END;
$$;

CREATE TRIGGER entries_set_updated_by_tenant
BEFORE UPDATE ON app.entries FOR EACH ROW
EXECUTE FUNCTION app.set_entry_update_info ();

-- ---------- 行レベルセキュリティ (RLS) ----------
-- ※ FORCE はかけない：所有者 app_owner (= SECURITY DEFINER 関数の実行者) は RLS をバイパスするため
-- アプリは必ず app_user ロールで接続すること。
ALTER TABLE app.spaces enable ROW level security;

ALTER TABLE app.space_members enable ROW level security;

ALTER TABLE app.entries enable ROW level security;

ALTER TABLE app.tenants enable ROW level security;

-- tenants: 名前解決用に参照のみ許可（必要に応じて絞る）
CREATE POLICY tenants_select ON app.tenants FOR
SELECT
  USING (TRUE);

-- spaces: 指定権限を持つスペースのみ参照・更新を許可
-- created_by の条件はINSERT ... RETURNING を通すために必要（作成直後はまだメンバー行がない）
CREATE POLICY spaces_select ON app.spaces FOR
SELECT
  USING (
    id = ANY (
      ARRAY(
        SELECT
          app.find_permitted_space_ids ('read')
      )
    )
    OR created_by = app.get_current_tenant_id ()
  );

CREATE POLICY spaces_insert ON app.spaces FOR insert
WITH
  CHECK (created_by = app.get_current_tenant_id ());

CREATE POLICY spaces_update ON app.spaces
FOR UPDATE
  USING (
    id = ANY (
      ARRAY(
        SELECT
          app.find_permitted_space_ids ('manage_members')
      )
    )
    OR created_by = app.get_current_tenant_id ()
  )
WITH
  CHECK (
    id = ANY (
      ARRAY(
        SELECT
          app.find_permitted_space_ids ('manage_members')
      )
    )
    OR created_by = app.get_current_tenant_id ()
  );

-- space_members: 同じスペースのメンバー一覧は見える。変更は manage_members 権限を持つテナントのみ許可
-- 物理削除はさせない（status='left' で論理削除する）
CREATE POLICY members_select ON app.space_members FOR
SELECT
  USING (
    space_id = ANY (
      ARRAY(
        SELECT
          app.find_permitted_space_ids ('read')
      )
    )
  );

CREATE POLICY members_insert ON app.space_members FOR insert
WITH
  CHECK (
    space_id = ANY (
      ARRAY(
        SELECT
          app.find_permitted_space_ids ('manage_members')
      )
    )
  );

CREATE POLICY members_update ON app.space_members
FOR UPDATE
  USING (
    space_id = ANY (
      ARRAY(
        SELECT
          app.find_permitted_space_ids ('manage_members')
      )
    )
  )
WITH
  CHECK (
    space_id = ANY (
      ARRAY(
        SELECT
          app.find_permitted_space_ids ('manage_members')
      )
    )
  );

-- entries
CREATE POLICY entries_select ON app.entries FOR
SELECT
  USING (
    space_id = ANY (
      ARRAY(
        SELECT
          app.find_permitted_space_ids ('read')
      )
    )
  );

CREATE POLICY entries_insert ON app.entries FOR insert
WITH
  CHECK (
    space_id = ANY (
      ARRAY(
        SELECT
          app.find_permitted_space_ids ('create')
      )
    )
    AND created_by_tenant = app.get_current_tenant_id ()
  );

CREATE POLICY entries_update ON app.entries
FOR UPDATE
  USING (
    space_id = ANY (
      ARRAY(
        SELECT
          app.find_permitted_space_ids ('update')
      )
    )
  )
WITH
  CHECK (
    space_id = ANY (
      ARRAY(
        SELECT
          app.find_permitted_space_ids ('update')
      )
    )
  );

-- 削除：作成者は常に可（メンバーである間）
--      それ以外は delete_any（全データ）または、delete_orphaned（孤立データのみ）の権限で可。
CREATE POLICY entries_delete ON app.entries FOR delete USING (
  space_id = ANY (
    ARRAY(
      SELECT
        app.find_permitted_space_ids ('read')
    )
  )
  AND (
    created_by_tenant = app.get_current_tenant_id ()
    OR space_id = ANY (
      ARRAY(
        SELECT
          app.find_permitted_space_ids ('delete_any')
      )
    )
    OR (
      space_id = ANY (
        ARRAY(
          SELECT
            app.find_permitted_space_ids ('delete_orphaned')
        )
      )
      AND NOT EXISTS (
        SELECT
          1
        FROM
          app.space_members AS m
        WHERE
          m.space_id = entries.space_id
          AND m.tenant_id = entries.created_by_tenant
          AND m.status = 'active'
      )
    )
  )
);

-- ---------- 権限付与（GRANT, 列レベル権限を含む) ----------
GRANT usage ON schema app TO app_user;

GRANT
EXECUTE ON function app.get_current_tenant_id () TO app_user;

GRANT
EXECUTE ON function app.find_permitted_space_ids (TEXT) TO app_user;

GRANT
SELECT
  ON app.tenants TO app_user;

GRANT
SELECT
,
  insert ON app.spaces TO app_user;

GRANT
UPDATE (name) ON app.spaces TO app_user;

GRANT
SELECT
,
  insert ON app.space_members TO app_user;

GRANT
UPDATE (role, status, updated_at) ON app.space_members TO app_user;

GRANT
SELECT
,
  insert,
  delete ON app.entries TO app_user;

-- space_id/ created_by_tenant は変更させない
GRANT
UPDATE (title, payload) ON app.entries TO app_user;

RESET ROLE;