-- ============================================================
-- ฐานข้อมูลแอปเก็บตัวอย่างน้ำบาดาลจากบ่อสังเกตการณ์
-- PostgreSQL 14+ และ PostGIS 3+
-- ทุกตารางใช้ UUID ที่สร้างจากเครื่องลูกข่ายได้ เพื่อรองรับการบันทึกออฟไลน์แล้ว sync
-- ============================================================

CREATE EXTENSION IF NOT EXISTS postgis;
CREATE EXTENSION IF NOT EXISTS pgcrypto;   -- gen_random_uuid()

-- ---------- ค่าแจงนับ ----------
CREATE TYPE user_role       AS ENUM ('field', 'manager', 'admin');
CREATE TYPE purge_method    AS ENUM ('volume', 'lowflow', 'bailer');
CREATE TYPE event_status    AS ENUM ('draft', 'submitted', 'approved');
CREATE TYPE sample_type     AS ENUM ('normal', 'duplicate', 'field_blank', 'equipment_blank', 'trip_blank');
CREATE TYPE coc_status      AS ENUM ('in_transit', 'received', 'cancelled');
CREATE TYPE tolerance_rule  AS ENUM ('abs', 'pct', 'either');

-- ---------- ผู้ใช้และโครงการ ----------
CREATE TABLE users (
    id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    name        text NOT NULL,
    email       text UNIQUE NOT NULL,
    role        user_role NOT NULL DEFAULT 'field',
    active      boolean NOT NULL DEFAULT true,
    created_at  timestamptz NOT NULL DEFAULT now(),
    updated_at  timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE projects (
    id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    code        text UNIQUE NOT NULL,
    name        text NOT NULL,
    agency      text,
    created_at  timestamptz NOT NULL DEFAULT now(),
    updated_at  timestamptz NOT NULL DEFAULT now(),
    updated_by  uuid REFERENCES users(id)
);

-- ---------- ทะเบียนบ่อสังเกตการณ์ ----------
CREATE TABLE wells (
    id                  uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    project_id          uuid REFERENCES projects(id),
    well_code           text UNIQUE NOT NULL,
    name                text,
    province            text,
    district            text,               -- อำเภอ
    subdistrict         text,               -- ตำบล
    geom                geometry(Point, 4326),
    casing_diameter_in  numeric(4,1) NOT NULL CHECK (casing_diameter_in > 0),
    well_depth_m        numeric(7,2) NOT NULL CHECK (well_depth_m > 0),   -- จากปากบ่อ (TOC)
    screen_top_m        numeric(7,2),       -- ท่อกรอง (ท่อเซาะร่อง) ด้านบน จาก TOC
    screen_bottom_m     numeric(7,2),       -- ท่อกรอง (ท่อเซาะร่อง) ด้านล่าง จาก TOC
    toc_elev_m          numeric(8,3),       -- ม.รทก.
    casing_material     text,
    status              text NOT NULL DEFAULT 'active',
    notes               text,
    created_at          timestamptz NOT NULL DEFAULT now(),
    updated_at          timestamptz NOT NULL DEFAULT now(),
    updated_by          uuid REFERENCES users(id),
    CHECK (screen_bottom_m IS NULL OR screen_top_m IS NULL OR screen_bottom_m > screen_top_m),
    CHECK (screen_bottom_m IS NULL OR screen_bottom_m <= well_depth_m)
);
CREATE INDEX wells_geom_idx ON wells USING gist (geom);
CREATE INDEX wells_project_idx ON wells (project_id);

-- ปริมาตรน้ำต่อความสูง 1 เมตร (ลิตร) จากขนาดท่อกรุ (นิ้ว)
CREATE FUNCTION liters_per_meter(diameter_in numeric) RETURNS numeric
LANGUAGE sql IMMUTABLE AS $$
    SELECT pi() * power(diameter_in * 0.0254 / 2, 2) * 1000
$$;

-- ---------- รอบการเก็บตัวอย่าง ----------
CREATE TABLE sampling_events (
    id                      uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    well_id                 uuid NOT NULL REFERENCES wells(id),
    event_code              text UNIQUE,
    started_at              timestamptz NOT NULL,
    ended_at                timestamptz,
    sampler_id              uuid REFERENCES users(id),
    team                    text,
    weather                 text,
    well_condition          text,
    condition_note          text,
    geom                    geometry(Point, 4326),        -- พิกัด ณ จุดเก็บ
    dtw_initial_m           numeric(7,2),                 -- ระดับน้ำก่อนสูบ จาก TOC
    depth_measured_m        numeric(7,2),
    purge_method            purge_method,
    purge_volumes_target    numeric(4,1) DEFAULT 3,       -- จำนวนเท่าของปริมาตรบ่อ
    pump_intake_m           numeric(7,2),                 -- Low-flow
    pump_type               text,
    flow_rate_lpm           numeric(6,3),
    bailer_volume_l         numeric(6,2),                 -- Bailer
    bailer_type             text,
    purged_dry              boolean NOT NULL DEFAULT false,
    recovery_min            numeric(6,1),
    status                  event_status NOT NULL DEFAULT 'draft',
    submitted_at            timestamptz,
    approved_by             uuid REFERENCES users(id),
    approved_at             timestamptz,
    notes                   text,
    created_at              timestamptz NOT NULL DEFAULT now(),
    updated_at              timestamptz NOT NULL DEFAULT now(),
    updated_by              uuid REFERENCES users(id),
    CHECK (flow_rate_lpm IS NULL OR flow_rate_lpm > 0)
);
CREATE INDEX events_well_time_idx ON sampling_events (well_id, started_at DESC);
CREATE INDEX events_status_idx ON sampling_events (status);

-- ---------- ค่าภาคสนามแต่ละครั้งที่อ่าน ----------
CREATE TABLE field_readings (
    id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    event_id        uuid NOT NULL REFERENCES sampling_events(id) ON DELETE CASCADE,
    seq             integer NOT NULL,
    read_at         timestamptz NOT NULL,
    cum_volume_l    numeric(9,2),
    bails_count     integer,
    flow_rate_lpm   numeric(6,3),
    dtw_m           numeric(7,2),
    ph              numeric(4,2) CHECK (ph BETWEEN 0 AND 14),
    ec_us_cm        numeric(9,1) CHECK (ec_us_cm >= 0),
    temp_c          numeric(4,1),
    do_mg_l         numeric(5,2) CHECK (do_mg_l >= 0),
    orp_mv          numeric(6,1),
    turbidity_ntu   numeric(7,2) CHECK (turbidity_ntu >= 0),
    tds_mg_l        numeric(9,1),
    is_stable       boolean,          -- ผลเทียบกับครั้งก่อน คำนวณโดยแอป
    created_at      timestamptz NOT NULL DEFAULT now(),
    updated_at      timestamptz NOT NULL DEFAULT now(),
    updated_by      uuid REFERENCES users(id),
    UNIQUE (event_id, seq)
);

-- ---------- ใบนำส่งตัวอย่าง (Chain of Custody) ----------
CREATE TABLE chain_of_custody (
    id                  uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    coc_code            text UNIQUE NOT NULL,
    lab_name            text NOT NULL,
    relinquished_by     text NOT NULL,
    relinquished_at     timestamptz NOT NULL,
    received_by         text,
    received_at         timestamptz,
    cooler_temp_c       numeric(4,1),
    status              coc_status NOT NULL DEFAULT 'in_transit',
    created_at          timestamptz NOT NULL DEFAULT now(),
    updated_at          timestamptz NOT NULL DEFAULT now(),
    updated_by          uuid REFERENCES users(id)
);

-- ---------- ขวดตัวอย่าง ----------
CREATE TABLE samples (
    id                  uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    event_id            uuid NOT NULL REFERENCES sampling_events(id) ON DELETE CASCADE,
    sample_code         text UNIQUE NOT NULL,
    sample_type         sample_type NOT NULL DEFAULT 'normal',
    parent_sample_id    uuid REFERENCES samples(id),      -- duplicate ชี้ไปยังตัวอย่างหลัก
    collected_at        timestamptz NOT NULL,
    container           text,
    volume_ml           integer,
    preservative        text,
    filtered            boolean NOT NULL DEFAULT false,
    analyses            text[] NOT NULL DEFAULT '{}',
    coc_id              uuid REFERENCES chain_of_custody(id),
    notes               text,
    created_at          timestamptz NOT NULL DEFAULT now(),
    updated_at          timestamptz NOT NULL DEFAULT now(),
    updated_by          uuid REFERENCES users(id),
    CHECK (sample_type <> 'duplicate' OR parent_sample_id IS NOT NULL)
);
CREATE INDEX samples_event_idx ON samples (event_id);
CREATE INDEX samples_coc_idx ON samples (coc_id);

-- ---------- รูปถ่าย ----------
CREATE TABLE photos (
    id           uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    entity_type  text NOT NULL CHECK (entity_type IN ('well', 'event', 'sample')),
    entity_id    uuid NOT NULL,
    file_url     text NOT NULL,
    caption      text,
    taken_at     timestamptz,
    geom         geometry(Point, 4326),
    created_at   timestamptz NOT NULL DEFAULT now(),
    updated_by   uuid REFERENCES users(id)
);
CREATE INDEX photos_entity_idx ON photos (entity_type, entity_id);

-- ---------- เกณฑ์ความคงที่ (ปรับได้) ----------
CREATE TABLE stabilization_criteria (
    id            uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    purge_method  purge_method,          -- NULL = ใช้กับทุกวิธี
    parameter     text NOT NULL,         -- ph, ec, temp, do, orp, turbidity
    abs_tol       numeric,
    pct_tol       numeric,
    floor_value   numeric,               -- เช่น ความขุ่นต่ำกว่า 5 NTU ถือว่าผ่าน
    rule          tolerance_rule NOT NULL,
    consecutive_n integer NOT NULL DEFAULT 3,
    updated_at    timestamptz NOT NULL DEFAULT now(),
    updated_by    uuid REFERENCES users(id),
    UNIQUE (purge_method, parameter)
);

INSERT INTO stabilization_criteria (purge_method, parameter, abs_tol, pct_tol, floor_value, rule) VALUES
    (NULL, 'ph',        0.1,  NULL, NULL, 'abs'),
    (NULL, 'ec',        NULL, 3,    NULL, 'pct'),
    (NULL, 'temp',      0.5,  NULL, NULL, 'abs'),
    (NULL, 'do',        0.2,  10,   NULL, 'either'),
    (NULL, 'orp',       10,   NULL, NULL, 'abs'),
    (NULL, 'turbidity', NULL, 10,   5,    'pct');

-- ---------- ประวัติการแก้ไข ----------
CREATE TABLE audit_log (
    id          bigserial PRIMARY KEY,
    table_name  text NOT NULL,
    row_id      uuid NOT NULL,
    action      text NOT NULL CHECK (action IN ('INSERT', 'UPDATE', 'DELETE')),
    old_data    jsonb,
    new_data    jsonb,
    user_id     uuid,
    at          timestamptz NOT NULL DEFAULT now()
);

CREATE FUNCTION audit_trigger() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    INSERT INTO audit_log (table_name, row_id, action, old_data, new_data, user_id)
    VALUES (
        TG_TABLE_NAME,
        COALESCE(NEW.id, OLD.id),
        TG_OP,
        CASE WHEN TG_OP <> 'INSERT' THEN to_jsonb(OLD) END,
        CASE WHEN TG_OP <> 'DELETE' THEN to_jsonb(NEW) END,
        CASE WHEN TG_OP <> 'DELETE' THEN NEW.updated_by ELSE OLD.updated_by END
    );
    RETURN COALESCE(NEW, OLD);
END $$;

CREATE FUNCTION touch_updated_at() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN NEW.updated_at := now(); RETURN NEW; END $$;

-- รอบที่อนุมัติแล้วห้ามแก้ไข ยกเว้นเปลี่ยนสถานะกลับเป็น draft
CREATE FUNCTION lock_approved_event() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF OLD.status = 'approved' AND NEW.status = 'approved' THEN
        RAISE EXCEPTION 'รอบการเก็บ % อนุมัติแล้ว ต้องเปิดแก้ไข (status = draft) ก่อน', OLD.id;
    END IF;
    RETURN NEW;
END $$;
CREATE TRIGGER sampling_events_lock BEFORE UPDATE ON sampling_events
    FOR EACH ROW EXECUTE FUNCTION lock_approved_event();

DO $$
DECLARE t text;
BEGIN
    FOREACH t IN ARRAY ARRAY['projects','wells','sampling_events','field_readings','samples','chain_of_custody']
    LOOP
        EXECUTE format('CREATE TRIGGER %I_audit AFTER INSERT OR UPDATE OR DELETE ON %I FOR EACH ROW EXECUTE FUNCTION audit_trigger()', t, t);
        EXECUTE format('CREATE TRIGGER %I_touch BEFORE UPDATE ON %I FOR EACH ROW EXECUTE FUNCTION touch_updated_at()', t, t);
    END LOOP;
END $$;

-- ---------- มุมมองสรุปรอบการเก็บ ----------
CREATE VIEW v_event_summary AS
SELECT
    e.id,
    w.well_code,
    e.started_at,
    e.purge_method,
    e.dtw_initial_m,
    w.well_depth_m - e.dtw_initial_m                                         AS water_column_m,
    (w.well_depth_m - e.dtw_initial_m) * liters_per_meter(w.casing_diameter_in) AS well_volume_l,
    CASE WHEN e.purge_method IN ('volume', 'bailer')
         THEN (w.well_depth_m - e.dtw_initial_m) * liters_per_meter(w.casing_diameter_in) * e.purge_volumes_target
    END                                                                      AS target_purge_l,
    (SELECT max(COALESCE(r.cum_volume_l, r.bails_count * e.bailer_volume_l))
       FROM field_readings r WHERE r.event_id = e.id)                        AS purged_l,
    (SELECT count(*) FROM field_readings r WHERE r.event_id = e.id)          AS n_readings,
    (SELECT count(*) FROM samples s WHERE s.event_id = e.id)                 AS n_samples,
    e.status
FROM sampling_events e
JOIN wells w ON w.id = e.well_id;
