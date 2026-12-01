-- DDS-слой (medallion: silver). Детализация новых банковских продуктов:
-- отделения, продукты, кредиты физлиц, график платежей, депозиты, начисления
-- процентов по депозитам, курсы валют. Плюс view клиентского продуктового профиля.
-- Новые объекты джойнятся со старыми объектами DDS/ODS:
--   core.manager_detail           -> branch_detail (менеджеры и клиенты отделения)
--   ext_ods.abs_corp_credit       -> branch_detail (корпоративные кредиты отделения)
--   ext_ods.abs_contract          -> product_detail, credit_detail, deposit_detail
--   ext_ods.abs_account           -> deposit_detail
--   core.individual_client_detail -> credit_detail, credit_payment_schedule_detail, deposit_detail
--   core.account_detail           -> deposit_detail, deposit_accrual_detail,
--                                    currency_rate_detail, v_client_product_portfolio
-- Предпосылка: ODS-скрипт scripts/ods_seed_bank_products.sql уже выполнен в БД ods.
-- Запускать в БД dds с ролью, имеющей маппинг на FDW-сервер ods_server.

-- ============================================================
-- 0. Импорт новых ODS-таблиц во внешнюю схему ext_ods (FDW ods_server)
-- ============================================================
IMPORT FOREIGN SCHEMA core
    LIMIT TO (
        abs_branch,
        abs_product,
        abs_credit,
        abs_credit_payment_schedule,
        abs_deposit,
        abs_deposit_accrual,
        abs_currency_rate
    )
    FROM SERVER ods_server INTO ext_ods;

-- ============================================================
-- 1. branch_detail — справочник отделений банка
--    Ключи: branch_cd -> credit_detail, deposit_detail, manager_detail
-- ============================================================
DROP TABLE IF EXISTS core.branch_detail;
CREATE TABLE core.branch_detail AS
WITH mgr AS (
    -- старый объект DDS: закрепление клиентов за менеджерами
    SELECT
        branch_cd,
        count(DISTINCT manager_id) AS managers_cnt,
        count(DISTINCT client_id) AS assigned_clients_cnt
    FROM core.manager_detail
    GROUP BY branch_cd
),
corp AS (
    -- старый объект ODS: корпоративные кредиты с привязкой к отделению
    SELECT
        branch_cd,
        count(*) AS corp_credits_cnt,
        sum(credit_amount_amt) AS corp_credit_amount_amt,
        sum(outstanding_debt_amt) AS corp_credit_debt_amt
    FROM dds.ext_ods.abs_corp_credit
    GROUP BY branch_cd
)
SELECT
    b.branch_cd,
    b.branch_name,
    b.branch_type_cd,
    b.city,
    b.region,
    b.address_txt,
    b.open_date,
    b.close_date,
    b.is_active_flg,
    current_date - b.open_date AS branch_age_days,
    coalesce(mgr.managers_cnt, 0) AS managers_cnt,
    coalesce(mgr.assigned_clients_cnt, 0) AS assigned_clients_cnt,
    coalesce(corp.corp_credits_cnt, 0) AS corp_credits_cnt,
    coalesce(corp.corp_credit_amount_amt, 0) AS corp_credit_amount_amt,
    coalesce(corp.corp_credit_debt_amt, 0) AS corp_credit_debt_amt,
    uuid_generate_v5(uuid_nil(), 0 :: text) AS source_system_id, -- ID системы-источника. Ссылка на dds.core.ref_source_system
    true AS is_active, -- Признак актуальности
    false AS is_deleted, -- Признак удаления записи в системе-источнике
    '1900-01-01 23:59:59.999' :: timestamp AS dwh_start_date, -- Дата начала действия записи
    '9999-12-31 23:59:59.999' :: timestamp AS dwh_end_date, -- Дата окончания действия записи
    uuid_generate_v5(uuid_nil(), 1 :: text) AS etl_process_id -- ID ETL процесса. Ссылка на справочник ref_etl_process
FROM dds.ext_ods.abs_branch b
LEFT JOIN mgr
    ON mgr.branch_cd = b.branch_cd
LEFT JOIN corp
    ON corp.branch_cd = b.branch_cd;

-- ============================================================
-- 2. product_detail — справочник банковских продуктов
--    Ключи: product_cd -> credit_detail, deposit_detail
-- ============================================================
DROP TABLE IF EXISTS core.product_detail;
CREATE TABLE core.product_detail AS
WITH ct AS (
    -- старый объект ODS: договоры, сгруппированные по типу (= группе продукта)
    SELECT
        contract_type,
        count(*) AS contracts_cnt
    FROM dds.ext_ods.abs_contract
    GROUP BY contract_type
)
SELECT
    p.product_id,
    p.product_cd,
    p.product_name,
    p.product_group_cd,
    p.currency_cd,
    p.rate_min_pct,
    p.rate_max_pct,
    p.rate_max_pct - p.rate_min_pct AS rate_spread_pct,
    p.term_min_months,
    p.term_max_months,
    p.amount_min_amt,
    p.amount_max_amt,
    p.is_active_flg,
    coalesce(ct.contracts_cnt, 0) AS contracts_cnt,
    uuid_generate_v5(uuid_nil(), 0 :: text) AS source_system_id, -- ID системы-источника. Ссылка на dds.core.ref_source_system
    true AS is_active, -- Признак актуальности
    false AS is_deleted, -- Признак удаления записи в системе-источнике
    '1900-01-01 23:59:59.999' :: timestamp AS dwh_start_date, -- Дата начала действия записи
    '9999-12-31 23:59:59.999' :: timestamp AS dwh_end_date, -- Дата окончания действия записи
    uuid_generate_v5(uuid_nil(), 1 :: text) AS etl_process_id -- ID ETL процесса. Ссылка на справочник ref_etl_process
FROM dds.ext_ods.abs_product p
LEFT JOIN ct
    ON ct.contract_type = case p.product_group_cd when 'account' then 'settlement' else p.product_group_cd end;

-- ============================================================
-- 3. credit_detail — кредиты физлиц с клиентским и продуктовым контекстом
--    Источники (все внутри dds): ext_ods.abs_credit -> ext_ods.abs_contract
--                               -> ext_ods.abs_product
--    Ключи: credit_id -> credit_payment_schedule_detail(credit_id)
-- ============================================================
DROP TABLE IF EXISTS core.credit_detail;
CREATE TABLE core.credit_detail AS
SELECT
    c.credit_id,
    c.contract_id,
    ct.contract_number,
    c.client_id,
    c.product_cd,
    p.product_name,
    p.product_group_cd,
    c.credit_amount_amt,
    c.currency_cd,
    c.interest_rate,
    c.credit_term_months,
    c.monthly_payment_amt,
    c.disbursement_date,
    c.first_payment_date,
    c.maturity_date,
    c.outstanding_debt_amt,
    c.overdue_debt_amt,
    c.overdue_days,
    c.contract_status_cd,
    c.branch_cd,
    c.manager_full_name,
    ic.full_name AS client_full_name,
    ic.income_level_cd,
    ic.employment_type_cd,
    round(c.outstanding_debt_amt / nullif(c.credit_amount_amt, 0) * 100, 2) AS debt_ratio_pct,
    c.maturity_date - current_date AS days_to_maturity,
    case when c.overdue_debt_amt > 0 then true else false end AS is_overdue_flg,
    uuid_generate_v5(uuid_nil(), 0 :: text) AS source_system_id, -- ID системы-источника. Ссылка на dds.core.ref_source_system
    true AS is_active, -- Признак актуальности
    false AS is_deleted, -- Признак удаления записи в системе-источнике
    '1900-01-01 23:59:59.999' :: timestamp AS dwh_start_date, -- Дата начала действия записи
    '9999-12-31 23:59:59.999' :: timestamp AS dwh_end_date, -- Дата окончания действия записи
    uuid_generate_v5(uuid_nil(), 1 :: text) AS etl_process_id -- ID ETL процесса. Ссылка на справочник ref_etl_process
FROM dds.ext_ods.abs_credit c
JOIN dds.ext_ods.abs_contract ct
    ON ct.contract_id = c.contract_id
LEFT JOIN dds.ext_ods.abs_product p
    ON p.product_cd = c.product_cd
LEFT JOIN core.individual_client_detail ic
    ON ic.client_id = c.client_id;

-- ============================================================
-- 4. credit_payment_schedule_detail — график платежей с признаками просрочки
--    Источники (все внутри dds): ext_ods.abs_credit_payment_schedule
--                               -> ext_ods.abs_credit
-- ============================================================
DROP TABLE IF EXISTS core.credit_payment_schedule_detail;
CREATE TABLE core.credit_payment_schedule_detail AS
SELECT
    s.schedule_id,
    s.credit_id,
    c.contract_id,
    c.client_id,
    c.product_cd,
    c.currency_cd,
    ic.full_name AS client_full_name,
    s.payment_no,
    s.due_date,
    s.principal_amt,
    s.interest_amt,
    s.penalty_amt,
    s.principal_amt + s.interest_amt + s.penalty_amt AS total_due_amt,
    s.paid_amt,
    s.paid_date,
    s.payment_status_cd,
    case
        when s.paid_date is not null then s.paid_date - s.due_date
        when s.due_date < current_date then current_date - s.due_date
        else 0
    end AS delay_days,
    case
        when coalesce(s.paid_amt, 0) >= s.principal_amt + s.interest_amt + s.penalty_amt then true
        else false
    end AS is_paid_flg,
    case
        when s.due_date < current_date
             and coalesce(s.paid_amt, 0) < s.principal_amt + s.interest_amt + s.penalty_amt then true
        else false
    end AS is_overdue_flg,
    uuid_generate_v5(uuid_nil(), 0 :: text) AS source_system_id, -- ID системы-источника. Ссылка на dds.core.ref_source_system
    true AS is_active, -- Признак актуальности
    false AS is_deleted, -- Признак удаления записи в системе-источнике
    '1900-01-01 23:59:59.999' :: timestamp AS dwh_start_date, -- Дата начала действия записи
    '9999-12-31 23:59:59.999' :: timestamp AS dwh_end_date, -- Дата окончания действия записи
    uuid_generate_v5(uuid_nil(), 1 :: text) AS etl_process_id -- ID ETL процесса. Ссылка на справочник ref_etl_process
FROM dds.ext_ods.abs_credit_payment_schedule s
JOIN dds.ext_ods.abs_credit c
    ON c.credit_id = s.credit_id
LEFT JOIN core.individual_client_detail ic
    ON ic.client_id = c.client_id;

-- ============================================================
-- 5. deposit_detail — депозиты с клиентским, договорным и продуктовым контекстом
--    Источники (все внутри dds): ext_ods.abs_deposit -> ext_ods.abs_contract
--                               -> ext_ods.abs_account -> ext_ods.abs_product
--    Ключи: deposit_id -> deposit_accrual_detail(deposit_id)
-- ============================================================
DROP TABLE IF EXISTS core.deposit_detail;
CREATE TABLE core.deposit_detail AS
SELECT
    d.deposit_id,
    d.contract_id,
    ct.contract_number,
    d.client_id,
    d.account_id,
    a.account_number,
    d.product_cd,
    p.product_name,
    p.product_group_cd,
    d.deposit_type_cd,
    d.amount_amt,
    d.currency_cd,
    d.interest_rate,
    d.term_months,
    d.open_date,
    d.maturity_date,
    d.close_date,
    d.capitalization_flg,
    d.deposit_status_cd,
    d.interest_paid_amt,
    d.branch_cd,
    ic.full_name AS client_full_name,
    ad.account_status,
    ad.balance_amt AS account_balance_amt,
    current_date - d.open_date AS deposit_age_days,
    d.maturity_date - current_date AS days_to_maturity,
    round(d.interest_paid_amt / nullif(d.amount_amt, 0) * 100, 2) AS interest_yield_pct,
    uuid_generate_v5(uuid_nil(), 0 :: text) AS source_system_id, -- ID системы-источника. Ссылка на dds.core.ref_source_system
    true AS is_active, -- Признак актуальности
    false AS is_deleted, -- Признак удаления записи в системе-источнике
    '1900-01-01 23:59:59.999' :: timestamp AS dwh_start_date, -- Дата начала действия записи
    '9999-12-31 23:59:59.999' :: timestamp AS dwh_end_date, -- Дата окончания действия записи
    uuid_generate_v5(uuid_nil(), 1 :: text) AS etl_process_id -- ID ETL процесса. Ссылка на справочник ref_etl_process
FROM dds.ext_ods.abs_deposit d
JOIN dds.ext_ods.abs_contract ct
    ON ct.contract_id = d.contract_id
LEFT JOIN dds.ext_ods.abs_account a
    ON a.account_id = d.account_id
LEFT JOIN dds.ext_ods.abs_product p
    ON p.product_cd = d.product_cd
LEFT JOIN core.account_detail ad
    ON ad.account_id = d.account_id
LEFT JOIN core.individual_client_detail ic
    ON ic.client_id = d.client_id;

-- ============================================================
-- 6. deposit_accrual_detail — начисления процентов по депозитам
--    Источники (все внутри dds): ext_ods.abs_deposit_accrual -> ext_ods.abs_deposit
-- ============================================================
DROP TABLE IF EXISTS core.deposit_accrual_detail;
CREATE TABLE core.deposit_accrual_detail AS
SELECT
    ac.accrual_id,
    ac.deposit_id,
    d.contract_id,
    d.client_id,
    d.currency_cd,
    d.interest_rate,
    ac.accrual_date,
    date_trunc('month', ac.accrual_date) :: date AS accrual_month,
    ac.accrual_amt,
    ac.paid_flg,
    ad.client_full_name,
    ad.account_status,
    ad.balance_amt AS account_balance_amt,
    uuid_generate_v5(uuid_nil(), 0 :: text) AS source_system_id, -- ID системы-источника. Ссылка на dds.core.ref_source_system
    true AS is_active, -- Признак актуальности
    false AS is_deleted, -- Признак удаления записи в системе-источнике
    '1900-01-01 23:59:59.999' :: timestamp AS dwh_start_date, -- Дата начала действия записи
    '9999-12-31 23:59:59.999' :: timestamp AS dwh_end_date, -- Дата окончания действия записи
    uuid_generate_v5(uuid_nil(), 1 :: text) AS etl_process_id -- ID ETL процесса. Ссылка на справочник ref_etl_process
FROM dds.ext_ods.abs_deposit_accrual ac
JOIN dds.ext_ods.abs_deposit d
    ON d.deposit_id = ac.deposit_id
LEFT JOIN core.account_detail ad
    ON ad.account_id = d.account_id;

-- ============================================================
-- 7. currency_rate_detail — курсы валют с изменением к предыдущей дате
--    Источник: ext_ods.abs_currency_rate
-- ============================================================
DROP TABLE IF EXISTS core.currency_rate_detail;
CREATE TABLE core.currency_rate_detail AS
WITH pos AS (
    -- старый объект DDS: текущая позиция по счетам в разрезе валют
    SELECT
        currency_cd,
        count(*) AS accounts_cnt,
        sum(balance_amt) AS total_balance_amt
    FROM core.account_detail
    GROUP BY currency_cd
)
SELECT
    r.rate_date,
    r.currency_cd,
    r.nominal,
    r.rate_amt,
    round(r.rate_amt / nullif(r.nominal, 0), 6) AS rate_per_unit_amt,
    lag(r.rate_amt / nullif(r.nominal, 0)) OVER (PARTITION BY r.currency_cd ORDER BY r.rate_date) AS prev_rate_per_unit_amt,
    round(
        (r.rate_amt / nullif(r.nominal, 0)
            / nullif(lag(r.rate_amt / nullif(r.nominal, 0)) OVER (PARTITION BY r.currency_cd ORDER BY r.rate_date), 0) - 1) * 100,
        4
    ) AS rate_change_pct,
    coalesce(pos.accounts_cnt, 0) AS accounts_cnt,
    coalesce(pos.total_balance_amt, 0) AS total_balance_amt,
    uuid_generate_v5(uuid_nil(), 0 :: text) AS source_system_id, -- ID системы-источника. Ссылка на dds.core.ref_source_system
    true AS is_active, -- Признак актуальности
    false AS is_deleted, -- Признак удаления записи в системе-источнике
    '1900-01-01 23:59:59.999' :: timestamp AS dwh_start_date, -- Дата начала действия записи
    '9999-12-31 23:59:59.999' :: timestamp AS dwh_end_date, -- Дата окончания действия записи
    uuid_generate_v5(uuid_nil(), 1 :: text) AS etl_process_id -- ID ETL процесса. Ссылка на справочник ref_etl_process
FROM dds.ext_ods.abs_currency_rate r
LEFT JOIN pos
    ON pos.currency_cd = r.currency_cd;

-- ============================================================
-- 8. v_client_product_portfolio — продуктовый профиль клиента (DDS-view)
--    Источники (все внутри dds): core.account_detail, core.credit_detail,
--                                core.deposit_detail.
--    Одна строка = клиент; клиенты без счетов, но с кредитом/депозитом тоже попадают.
-- ============================================================
CREATE OR REPLACE VIEW core.v_client_product_portfolio AS
WITH client_ids AS (
    SELECT client_id FROM core.account_detail
    UNION
    SELECT client_id FROM core.credit_detail
    UNION
    SELECT client_id FROM core.deposit_detail
),
cli AS (
    SELECT
        ci.client_id,
        max(ad.client_full_name) AS client_full_name
    FROM client_ids ci
    LEFT JOIN core.account_detail ad
        ON ad.client_id = ci.client_id
    GROUP BY ci.client_id
),
acc AS (
    SELECT
        client_id,
        count(*) AS accounts_cnt,
        sum(balance_amt) AS total_balance_amt
    FROM core.account_detail
    GROUP BY client_id
),
cr AS (
    SELECT
        client_id,
        count(*) AS credits_cnt,
        sum(credit_amount_amt) AS total_credit_amt,
        sum(outstanding_debt_amt) AS total_credit_debt_amt,
        sum(overdue_debt_amt) AS total_overdue_amt
    FROM core.credit_detail
    WHERE contract_status_cd = 'active'
    GROUP BY client_id
),
dp AS (
    SELECT
        client_id,
        count(*) AS deposits_cnt,
        sum(amount_amt) AS total_deposit_amt
    FROM core.deposit_detail
    WHERE deposit_status_cd = 'active'
    GROUP BY client_id
)
SELECT
    cl.client_id,
    cl.client_full_name,
    coalesce(acc.accounts_cnt, 0) AS accounts_cnt,
    coalesce(acc.total_balance_amt, 0) AS total_balance_amt,
    coalesce(cr.credits_cnt, 0) AS credits_cnt,
    coalesce(cr.total_credit_amt, 0) AS total_credit_amt,
    coalesce(cr.total_credit_debt_amt, 0) AS total_credit_debt_amt,
    coalesce(cr.total_overdue_amt, 0) AS total_overdue_amt,
    coalesce(dp.deposits_cnt, 0) AS deposits_cnt,
    coalesce(dp.total_deposit_amt, 0) AS total_deposit_amt,
    coalesce(acc.accounts_cnt, 0) + coalesce(cr.credits_cnt, 0) + coalesce(dp.deposits_cnt, 0) AS products_cnt,
    coalesce(acc.total_balance_amt, 0) + coalesce(dp.total_deposit_amt, 0) - coalesce(cr.total_credit_debt_amt, 0) AS net_position_amt
FROM cli cl
LEFT JOIN acc
    ON acc.client_id = cl.client_id
LEFT JOIN cr
    ON cr.client_id = cl.client_id
LEFT JOIN dp
    ON dp.client_id = cl.client_id;
