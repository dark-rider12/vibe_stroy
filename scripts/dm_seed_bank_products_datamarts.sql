-- DM-слой (medallion: gold). Витрины по банковским продуктам: кредитный портфель,
-- платёжная дисциплина, депозитный портфель, календарь погашений, эффективность
-- отделений, кросс-продажи, процентная маржа, валютная позиция.
-- Новые витрины джойнятся со старыми объектами DM/DDS:
--   ext_dds.account_detail           -> branch_performance_overview, client_product_portfolio,
--                                       currency_exposure_analysis, interest_margin_analysis
--   ext_dds.manager_detail           -> branch_performance_overview, interest_margin_analysis
--   ext_dds.card_payment_detail      -> interest_margin_analysis
--   core.client_scoring_model        -> credit_portfolio_overview,
--                                       credit_payment_discipline_analysis,
--                                       client_product_portfolio, v_credit_risk_summary
--   core.client_revenue_potential    -> deposit_portfolio_overview, client_product_portfolio
--   core.account_balance_dynamics    -> deposit_maturity_forecast
-- Предпосылка: DDS-скрипт scripts/dds_seed_bank_products_detail.sql уже выполнен в БД dds.
-- Запускать в БД dm с ролью, имеющей маппинг на FDW-сервер dds_server.
-- В БД dm нет расширения uuid-ossp, поэтому технические UUID заданы литералами.

-- ============================================================
-- 0. Импорт новых DDS-таблиц во внешнюю схему ext_dds (FDW dds_server)
-- ============================================================
IMPORT FOREIGN SCHEMA core
    LIMIT TO (
        branch_detail,
        product_detail,
        credit_detail,
        credit_payment_schedule_detail,
        deposit_detail,
        deposit_accrual_detail,
        currency_rate_detail
    )
    FROM SERVER dds_server INTO ext_dds;

-- ============================================================
-- 1. credit_portfolio_overview — кредитный портфель по продукту, валюте и отделению
--    Источники: ext_dds.credit_detail + ext_dds.product_detail + ext_dds.branch_detail
-- ============================================================
DROP TABLE IF EXISTS core.credit_portfolio_overview;
CREATE TABLE core.credit_portfolio_overview AS
SELECT
    c.product_cd,
    p.product_name,
    p.product_group_cd,
    c.currency_cd,
    c.branch_cd,
    b.branch_name,
    b.city,
    count(*) AS credits_cnt,
    count(DISTINCT c.client_id) AS clients_cnt,
    count(*) FILTER (WHERE c.contract_status_cd = 'active') AS active_credits_cnt,
    count(*) FILTER (WHERE c.is_overdue_flg) AS overdue_credits_cnt,
    sum(c.credit_amount_amt) AS total_credit_amt,
    sum(c.outstanding_debt_amt) AS total_outstanding_amt,
    sum(c.overdue_debt_amt) AS total_overdue_amt,
    round(avg(c.interest_rate), 2) AS avg_interest_rate,
    round(avg(c.credit_term_months), 1) AS avg_term_months,
    max(c.overdue_days) AS max_overdue_days,
    round(sum(c.overdue_debt_amt) / nullif(sum(c.outstanding_debt_amt), 0) * 100, 2) AS npl_ratio_pct,
    round(sum(c.outstanding_debt_amt) / nullif(sum(c.credit_amount_amt), 0) * 100, 2) AS portfolio_utilization_pct,
    round(avg(cs.behavior_score), 2) AS avg_client_behavior_score,
    '00000000-0000-0000-0000-000000000000' :: uuid AS source_system_id, -- ID системы-источника. Ссылка на dds.core.ref_source_system
    true AS is_active, -- Признак актуальности
    false AS is_deleted, -- Признак удаления записи в системе-источнике
    '1900-01-01 23:59:59.999' :: timestamp AS dwh_start_date, -- Дата начала действия записи
    '9999-12-31 23:59:59.999' :: timestamp AS dwh_end_date, -- Дата окончания действия записи
    '00000000-0000-0000-0000-000000000001' :: uuid AS etl_process_id -- ID ETL процесса. Ссылка на справочник ref_etl_process
FROM dm.ext_dds.credit_detail c
LEFT JOIN dm.ext_dds.product_detail p
    ON p.product_cd = c.product_cd
LEFT JOIN dm.ext_dds.branch_detail b
    ON b.branch_cd = c.branch_cd
LEFT JOIN dm.core.client_scoring_model cs
    ON cs.client_id = c.client_id
GROUP BY
    c.product_cd,
    p.product_name,
    p.product_group_cd,
    c.currency_cd,
    c.branch_cd,
    b.branch_name,
    b.city;

-- ============================================================
-- 2. credit_payment_discipline_analysis — платёжная дисциплина по каждому кредиту
--    Источники: ext_dds.credit_detail + ext_dds.credit_payment_schedule_detail
--               + ext_dds.product_detail
-- ============================================================
DROP TABLE IF EXISTS core.credit_payment_discipline_analysis;
CREATE TABLE core.credit_payment_discipline_analysis AS
WITH pay AS (
    SELECT
        credit_id,
        count(*) AS payments_cnt,
        count(*) FILTER (WHERE is_paid_flg) AS paid_payments_cnt,
        count(*) FILTER (WHERE is_overdue_flg) AS overdue_payments_cnt,
        count(*) FILTER (WHERE is_paid_flg AND delay_days <= 0) AS on_time_payments_cnt,
        sum(total_due_amt) AS total_due_amt,
        coalesce(sum(paid_amt), 0) AS total_paid_amt,
        max(delay_days) AS max_delay_days,
        min(paid_date) AS first_payment_date,
        max(paid_date) AS last_payment_date
    FROM dm.ext_dds.credit_payment_schedule_detail
    GROUP BY credit_id
)
SELECT
    c.credit_id,
    c.contract_id,
    c.contract_number,
    c.client_id,
    c.product_cd,
    p.product_name,
    c.currency_cd,
    c.branch_cd,
    c.credit_amount_amt,
    c.outstanding_debt_amt,
    c.overdue_debt_amt,
    c.overdue_days,
    coalesce(pay.payments_cnt, 0) AS payments_cnt,
    coalesce(pay.paid_payments_cnt, 0) AS paid_payments_cnt,
    coalesce(pay.overdue_payments_cnt, 0) AS overdue_payments_cnt,
    coalesce(pay.on_time_payments_cnt, 0) AS on_time_payments_cnt,
    coalesce(pay.total_due_amt, 0) AS total_due_amt,
    coalesce(pay.total_paid_amt, 0) AS total_paid_amt,
    round(coalesce(pay.total_paid_amt, 0) / nullif(pay.total_due_amt, 0) * 100, 2) AS collection_rate_pct,
    coalesce(pay.max_delay_days, 0) AS max_delay_days,
    pay.first_payment_date,
    pay.last_payment_date,
    case
        when coalesce(pay.max_delay_days, 0) > 30 or c.overdue_days > 30 then 'high'
        when coalesce(pay.max_delay_days, 0) > 0 or c.overdue_days > 0 then 'medium'
        else 'low'
    end AS discipline_grade,
    cs.behavior_score AS client_behavior_score,
    cs.wealth_grade AS client_wealth_grade,
    '00000000-0000-0000-0000-000000000000' :: uuid AS source_system_id, -- ID системы-источника. Ссылка на dds.core.ref_source_system
    true AS is_active, -- Признак актуальности
    false AS is_deleted, -- Признак удаления записи в системе-источнике
    '1900-01-01 23:59:59.999' :: timestamp AS dwh_start_date, -- Дата начала действия записи
    '9999-12-31 23:59:59.999' :: timestamp AS dwh_end_date, -- Дата окончания действия записи
    '00000000-0000-0000-0000-000000000001' :: uuid AS etl_process_id -- ID ETL процесса. Ссылка на справочник ref_etl_process
FROM dm.ext_dds.credit_detail c
LEFT JOIN pay
    ON pay.credit_id = c.credit_id
LEFT JOIN dm.ext_dds.product_detail p
    ON p.product_cd = c.product_cd
LEFT JOIN dm.core.client_scoring_model cs
    ON cs.client_id = c.client_id;

-- ============================================================
-- 3. deposit_portfolio_overview — депозитный портфель по продукту, типу и отделению
--    Источники: ext_dds.deposit_detail + ext_dds.deposit_accrual_detail
--               + ext_dds.product_detail + ext_dds.branch_detail
-- ============================================================
DROP TABLE IF EXISTS core.deposit_portfolio_overview;
CREATE TABLE core.deposit_portfolio_overview AS
WITH acc AS (
    SELECT
        deposit_id,
        count(*) AS accruals_cnt,
        sum(accrual_amt) AS accrued_amt
    FROM dm.ext_dds.deposit_accrual_detail
    GROUP BY deposit_id
),
rp AS (
    -- старый объект DM: доходный потенциал клиента (одна строка на клиента)
    SELECT
        client_id,
        avg(avg_monthly_inflow) AS avg_monthly_inflow
    FROM dm.core.client_revenue_potential
    GROUP BY client_id
)
SELECT
    d.product_cd,
    p.product_name,
    d.deposit_type_cd,
    d.currency_cd,
    d.branch_cd,
    b.branch_name,
    b.city,
    count(*) AS deposits_cnt,
    count(*) FILTER (WHERE d.deposit_status_cd = 'active') AS active_deposits_cnt,
    sum(d.amount_amt) AS total_deposit_amt,
    round(avg(d.amount_amt), 2) AS avg_deposit_amt,
    sum(d.interest_paid_amt) AS total_interest_paid_amt,
    coalesce(sum(acc.accrued_amt), 0) AS total_accrued_amt,
    round(avg(d.interest_rate), 2) AS avg_interest_rate,
    round(avg(d.term_months), 1) AS avg_term_months,
    round(avg(rp.avg_monthly_inflow), 2) AS avg_client_monthly_inflow,
    count(*) FILTER (WHERE d.days_to_maturity BETWEEN 0 AND 30) AS maturing_30d_cnt,
    count(*) FILTER (WHERE d.days_to_maturity BETWEEN 0 AND 90) AS maturing_90d_cnt,
    '00000000-0000-0000-0000-000000000000' :: uuid AS source_system_id, -- ID системы-источника. Ссылка на dds.core.ref_source_system
    true AS is_active, -- Признак актуальности
    false AS is_deleted, -- Признак удаления записи в системе-источнике
    '1900-01-01 23:59:59.999' :: timestamp AS dwh_start_date, -- Дата начала действия записи
    '9999-12-31 23:59:59.999' :: timestamp AS dwh_end_date, -- Дата окончания действия записи
    '00000000-0000-0000-0000-000000000001' :: uuid AS etl_process_id -- ID ETL процесса. Ссылка на справочник ref_etl_process
FROM dm.ext_dds.deposit_detail d
LEFT JOIN acc
    ON acc.deposit_id = d.deposit_id
LEFT JOIN dm.ext_dds.product_detail p
    ON p.product_cd = d.product_cd
LEFT JOIN dm.ext_dds.branch_detail b
    ON b.branch_cd = d.branch_cd
LEFT JOIN rp
    ON rp.client_id = d.client_id
GROUP BY
    d.product_cd,
    p.product_name,
    d.deposit_type_cd,
    d.currency_cd,
    d.branch_cd,
    b.branch_name,
    b.city;

-- ============================================================
-- 4. deposit_maturity_forecast — календарь погашений депозитов и ожидаемые выплаты
--    Источники: ext_dds.deposit_detail + ext_dds.deposit_accrual_detail
--               + ext_dds.product_detail + ext_dds.branch_detail
-- ============================================================
DROP TABLE IF EXISTS core.deposit_maturity_forecast;
CREATE TABLE core.deposit_maturity_forecast AS
WITH acc AS (
    SELECT
        deposit_id,
        sum(accrual_amt) AS accrued_amt,
        max(accrual_date) AS last_accrual_date
    FROM dm.ext_dds.deposit_accrual_detail
    GROUP BY deposit_id
),
bal AS (
    -- старый объект DM: последний известный остаток по счёту депозита
    SELECT
        account_id,
        balance_date,
        balance_amt
    FROM (
        SELECT
            account_id,
            balance_date,
            balance_amt,
            row_number() OVER (PARTITION BY account_id ORDER BY balance_date DESC) AS rn
        FROM dm.core.account_balance_dynamics
    ) t
    WHERE rn = 1
)
SELECT
    d.deposit_id,
    d.contract_id,
    d.contract_number,
    d.client_id,
    d.product_cd,
    p.product_name,
    d.deposit_type_cd,
    d.currency_cd,
    d.amount_amt,
    d.interest_rate,
    d.open_date,
    d.maturity_date,
    date_trunc('month', d.maturity_date) :: date AS maturity_month,
    d.days_to_maturity,
    coalesce(acc.accrued_amt, 0) AS accrued_amt,
    d.interest_paid_amt,
    d.amount_amt + coalesce(acc.accrued_amt, 0) AS expected_payout_amt,
    acc.last_accrual_date,
    bal.balance_amt AS account_last_balance_amt,
    bal.balance_date AS account_last_balance_date,
    case
        when d.deposit_status_cd <> 'active' then 'closed'
        when d.days_to_maturity < 0 then 'overdue_maturity'
        when d.days_to_maturity <= 30 then 'next_30_days'
        when d.days_to_maturity <= 90 then 'next_90_days'
        else 'later'
    end AS maturity_bucket,
    d.branch_cd,
    b.branch_name,
    '00000000-0000-0000-0000-000000000000' :: uuid AS source_system_id, -- ID системы-источника. Ссылка на dds.core.ref_source_system
    true AS is_active, -- Признак актуальности
    false AS is_deleted, -- Признак удаления записи в системе-источнике
    '1900-01-01 23:59:59.999' :: timestamp AS dwh_start_date, -- Дата начала действия записи
    '9999-12-31 23:59:59.999' :: timestamp AS dwh_end_date, -- Дата окончания действия записи
    '00000000-0000-0000-0000-000000000001' :: uuid AS etl_process_id -- ID ETL процесса. Ссылка на справочник ref_etl_process
FROM dm.ext_dds.deposit_detail d
LEFT JOIN acc
    ON acc.deposit_id = d.deposit_id
LEFT JOIN dm.ext_dds.product_detail p
    ON p.product_cd = d.product_cd
LEFT JOIN dm.ext_dds.branch_detail b
    ON b.branch_cd = d.branch_cd
LEFT JOIN bal
    ON bal.account_id = d.account_id;

-- ============================================================
-- 5. branch_performance_overview — эффективность отделений: клиенты, кредиты, депозиты
--    Источники: ext_dds.branch_detail + ext_dds.manager_detail
--               + ext_dds.credit_detail + ext_dds.deposit_detail
-- ============================================================
DROP TABLE IF EXISTS core.branch_performance_overview;
CREATE TABLE core.branch_performance_overview AS
WITH cl AS (
    SELECT
        branch_cd,
        count(DISTINCT client_id) AS clients_cnt,
        count(DISTINCT manager_id) AS managers_cnt
    FROM dm.ext_dds.manager_detail
    GROUP BY branch_cd
),
bc AS (
    -- старый объект DDS: один клиент = одно отделение (минимум по менеджерам)
    SELECT
        client_id,
        min(branch_cd) AS branch_cd
    FROM dm.ext_dds.manager_detail
    GROUP BY client_id
),
ac AS (
    -- старый объект DDS: счета и остатки клиентов в разрезе отделений
    SELECT
        bc.branch_cd,
        count(*) AS accounts_cnt,
        sum(a.balance_amt) AS total_balance_amt
    FROM dm.ext_dds.account_detail a
    JOIN bc
        ON bc.client_id = a.client_id
    GROUP BY bc.branch_cd
),
cr AS (
    SELECT
        branch_cd,
        count(*) AS credits_cnt,
        sum(credit_amount_amt) AS credit_portfolio_amt,
        sum(outstanding_debt_amt) AS credit_debt_amt,
        sum(overdue_debt_amt) AS credit_overdue_amt
    FROM dm.ext_dds.credit_detail
    GROUP BY branch_cd
),
dp AS (
    SELECT
        branch_cd,
        count(*) AS deposits_cnt,
        sum(amount_amt) AS deposit_portfolio_amt,
        sum(interest_paid_amt) AS deposit_interest_paid_amt
    FROM dm.ext_dds.deposit_detail
    GROUP BY branch_cd
)
SELECT
    b.branch_cd,
    b.branch_name,
    b.branch_type_cd,
    b.city,
    b.region,
    b.is_active_flg,
    coalesce(cl.clients_cnt, 0) AS clients_cnt,
    coalesce(cl.managers_cnt, 0) AS managers_cnt,
    coalesce(ac.accounts_cnt, 0) AS accounts_cnt,
    coalesce(ac.total_balance_amt, 0) AS total_balance_amt,
    coalesce(cr.credits_cnt, 0) AS credits_cnt,
    coalesce(cr.credit_portfolio_amt, 0) AS credit_portfolio_amt,
    coalesce(cr.credit_debt_amt, 0) AS credit_debt_amt,
    coalesce(cr.credit_overdue_amt, 0) AS credit_overdue_amt,
    coalesce(dp.deposits_cnt, 0) AS deposits_cnt,
    coalesce(dp.deposit_portfolio_amt, 0) AS deposit_portfolio_amt,
    coalesce(dp.deposit_interest_paid_amt, 0) AS deposit_interest_paid_amt,
    coalesce(cr.credit_debt_amt, 0) - coalesce(dp.deposit_portfolio_amt, 0) AS net_position_amt,
    coalesce(cr.credits_cnt, 0) + coalesce(dp.deposits_cnt, 0) AS products_cnt,
    '00000000-0000-0000-0000-000000000000' :: uuid AS source_system_id, -- ID системы-источника. Ссылка на dds.core.ref_source_system
    true AS is_active, -- Признак актуальности
    false AS is_deleted, -- Признак удаления записи в системе-источнике
    '1900-01-01 23:59:59.999' :: timestamp AS dwh_start_date, -- Дата начала действия записи
    '9999-12-31 23:59:59.999' :: timestamp AS dwh_end_date, -- Дата окончания действия записи
    '00000000-0000-0000-0000-000000000001' :: uuid AS etl_process_id -- ID ETL процесса. Ссылка на справочник ref_etl_process
FROM dm.ext_dds.branch_detail b
LEFT JOIN cl
    ON cl.branch_cd = b.branch_cd
LEFT JOIN ac
    ON ac.branch_cd = b.branch_cd
LEFT JOIN cr
    ON cr.branch_cd = b.branch_cd
LEFT JOIN dp
    ON dp.branch_cd = b.branch_cd;

-- ============================================================
-- 6. client_product_portfolio — кросс-продажи: продукты клиента и чистая позиция
--    Источники: ext_dds.account_detail + ext_dds.credit_detail + ext_dds.deposit_detail
-- ============================================================
DROP TABLE IF EXISTS core.client_product_portfolio;
CREATE TABLE core.client_product_portfolio AS
WITH acc AS (
    SELECT
        client_id,
        count(*) AS accounts_cnt,
        sum(balance_amt) AS total_balance_amt,
        max(client_full_name) AS client_full_name,
        max(client_status) AS client_status
    FROM dm.ext_dds.account_detail
    GROUP BY client_id
),
cr AS (
    SELECT
        client_id,
        count(*) AS credits_cnt,
        sum(credit_amount_amt) AS total_credit_amt,
        sum(outstanding_debt_amt) AS total_credit_debt_amt,
        sum(overdue_debt_amt) AS total_overdue_amt
    FROM dm.ext_dds.credit_detail
    WHERE contract_status_cd = 'active'
    GROUP BY client_id
),
dp AS (
    SELECT
        client_id,
        count(*) AS deposits_cnt,
        sum(amount_amt) AS total_deposit_amt,
        sum(interest_paid_amt) AS total_deposit_interest_amt
    FROM dm.ext_dds.deposit_detail
    WHERE deposit_status_cd = 'active'
    GROUP BY client_id
),
ids AS (
    SELECT client_id FROM acc
    UNION
    SELECT client_id FROM cr
    UNION
    SELECT client_id FROM dp
)
SELECT
    i.client_id,
    acc.client_full_name,
    acc.client_status,
    coalesce(acc.accounts_cnt, 0) AS accounts_cnt,
    coalesce(acc.total_balance_amt, 0) AS total_balance_amt,
    coalesce(cr.credits_cnt, 0) AS credits_cnt,
    coalesce(cr.total_credit_amt, 0) AS total_credit_amt,
    coalesce(cr.total_credit_debt_amt, 0) AS total_credit_debt_amt,
    coalesce(cr.total_overdue_amt, 0) AS total_overdue_amt,
    coalesce(dp.deposits_cnt, 0) AS deposits_cnt,
    coalesce(dp.total_deposit_amt, 0) AS total_deposit_amt,
    coalesce(dp.total_deposit_interest_amt, 0) AS total_deposit_interest_amt,
    cs.behavior_score AS client_behavior_score,
    cs.wealth_grade AS client_wealth_grade,
    rp.client_segment AS revenue_segment,
    coalesce(acc.accounts_cnt, 0) + coalesce(cr.credits_cnt, 0) + coalesce(dp.deposits_cnt, 0) AS products_cnt,
    coalesce(acc.total_balance_amt, 0) + coalesce(dp.total_deposit_amt, 0) - coalesce(cr.total_credit_debt_amt, 0) AS net_worth_amt,
    case
        when coalesce(cr.total_overdue_amt, 0) > 0 then 'risk'
        when coalesce(acc.accounts_cnt, 0) + coalesce(cr.credits_cnt, 0) + coalesce(dp.deposits_cnt, 0) >= 3 then 'cross_sell'
        else 'single_product'
    end AS client_segment,
    '00000000-0000-0000-0000-000000000000' :: uuid AS source_system_id, -- ID системы-источника. Ссылка на dds.core.ref_source_system
    true AS is_active, -- Признак актуальности
    false AS is_deleted, -- Признак удаления записи в системе-источнике
    '1900-01-01 23:59:59.999' :: timestamp AS dwh_start_date, -- Дата начала действия записи
    '9999-12-31 23:59:59.999' :: timestamp AS dwh_end_date, -- Дата окончания действия записи
    '00000000-0000-0000-0000-000000000001' :: uuid AS etl_process_id -- ID ETL процесса. Ссылка на справочник ref_etl_process
FROM ids i
LEFT JOIN acc
    ON acc.client_id = i.client_id
LEFT JOIN cr
    ON cr.client_id = i.client_id
LEFT JOIN dp
    ON dp.client_id = i.client_id
LEFT JOIN dm.core.client_scoring_model cs
    ON cs.client_id = i.client_id
LEFT JOIN dm.core.client_revenue_potential rp
    ON rp.client_id = i.client_id;

-- ============================================================
-- 7. interest_margin_analysis — процентные доходы (кредиты) и расходы (депозиты)
--    Источники: ext_dds.credit_payment_schedule_detail + ext_dds.credit_detail
--               + ext_dds.deposit_accrual_detail + ext_dds.deposit_detail
--               + ext_dds.product_detail + ext_dds.branch_detail
-- ============================================================
DROP TABLE IF EXISTS core.interest_margin_analysis;
CREATE TABLE core.interest_margin_analysis AS
WITH branch_by_client AS (
    -- старый объект DDS: один клиент = одно отделение
    SELECT
        client_id,
        min(branch_cd) AS branch_cd
    FROM dm.ext_dds.manager_detail
    GROUP BY client_id
),
credit_income AS (
    SELECT
        c.branch_cd,
        c.product_cd,
        sum(s.interest_amt) AS interest_income_amt
    FROM dm.ext_dds.credit_payment_schedule_detail s
    JOIN dm.ext_dds.credit_detail c
        ON c.credit_id = s.credit_id
    WHERE s.is_paid_flg
    GROUP BY c.branch_cd, c.product_cd
),
card_income AS (
    -- старый объект DDS: проценты по карточным платежам
    SELECT
        bc.branch_cd,
        'CARD_DEBIT' :: text AS product_cd,
        sum(p.interest_amt) AS interest_income_amt
    FROM dm.ext_dds.card_payment_detail p
    JOIN dm.ext_dds.account_detail a
        ON a.account_id = p.account_id
    JOIN branch_by_client bc
        ON bc.client_id = a.client_id
    GROUP BY bc.branch_cd
),
income AS (
    SELECT
        branch_cd,
        product_cd,
        sum(interest_income_amt) AS interest_income_amt
    FROM (
        SELECT branch_cd, product_cd, interest_income_amt FROM credit_income
        UNION ALL
        SELECT branch_cd, product_cd, interest_income_amt FROM card_income
    ) u
    GROUP BY branch_cd, product_cd
),
expense AS (
    SELECT
        d.branch_cd,
        d.product_cd,
        sum(a.accrual_amt) AS interest_expense_amt
    FROM dm.ext_dds.deposit_accrual_detail a
    JOIN dm.ext_dds.deposit_detail d
        ON d.deposit_id = a.deposit_id
    GROUP BY d.branch_cd, d.product_cd
)
SELECT
    coalesce(i.branch_cd, e.branch_cd) AS branch_cd,
    b.branch_name,
    coalesce(i.product_cd, e.product_cd) AS product_cd,
    p.product_name,
    coalesce(i.interest_income_amt, 0) AS interest_income_amt,
    coalesce(e.interest_expense_amt, 0) AS interest_expense_amt,
    coalesce(i.interest_income_amt, 0) - coalesce(e.interest_expense_amt, 0) AS interest_margin_amt,
    round(
        (coalesce(i.interest_income_amt, 0) - coalesce(e.interest_expense_amt, 0))
            / nullif(coalesce(i.interest_income_amt, 0), 0) * 100,
        2
    ) AS margin_ratio_pct,
    '00000000-0000-0000-0000-000000000000' :: uuid AS source_system_id, -- ID системы-источника. Ссылка на dds.core.ref_source_system
    true AS is_active, -- Признак актуальности
    false AS is_deleted, -- Признак удаления записи в системе-источнике
    '1900-01-01 23:59:59.999' :: timestamp AS dwh_start_date, -- Дата начала действия записи
    '9999-12-31 23:59:59.999' :: timestamp AS dwh_end_date, -- Дата окончания действия записи
    '00000000-0000-0000-0000-000000000001' :: uuid AS etl_process_id -- ID ETL процесса. Ссылка на справочник ref_etl_process
FROM income i
FULL JOIN expense e
    ON e.branch_cd = i.branch_cd
   AND e.product_cd = i.product_cd
LEFT JOIN dm.ext_dds.branch_detail b
    ON b.branch_cd = coalesce(i.branch_cd, e.branch_cd)
LEFT JOIN dm.ext_dds.product_detail p
    ON p.product_cd = coalesce(i.product_cd, e.product_cd);

-- ============================================================
-- 8. currency_exposure_analysis — валютная позиция банка с рублёвым эквивалентом
--    Источники: ext_dds.account_detail + ext_dds.credit_detail
--               + ext_dds.deposit_detail + ext_dds.currency_rate_detail
-- ============================================================
DROP TABLE IF EXISTS core.currency_exposure_analysis;
CREATE TABLE core.currency_exposure_analysis AS
WITH bal AS (
    SELECT
        currency_cd,
        count(*) AS accounts_cnt,
        sum(balance_amt) AS accounts_balance_amt
    FROM dm.ext_dds.account_detail
    GROUP BY currency_cd
),
cr AS (
    SELECT
        currency_cd,
        count(*) AS credits_cnt,
        sum(outstanding_debt_amt) AS credit_debt_amt
    FROM dm.ext_dds.credit_detail
    GROUP BY currency_cd
),
dp AS (
    SELECT
        currency_cd,
        count(*) AS deposits_cnt,
        sum(amount_amt) AS deposit_amt
    FROM dm.ext_dds.deposit_detail
    GROUP BY currency_cd
),
rate AS (
    SELECT
        currency_cd,
        rate_per_unit_amt
    FROM dm.ext_dds.currency_rate_detail
    WHERE rate_date = (SELECT max(rate_date) FROM dm.ext_dds.currency_rate_detail)
),
cur AS (
    SELECT currency_cd FROM bal
    UNION
    SELECT currency_cd FROM cr
    UNION
    SELECT currency_cd FROM dp
)
SELECT
    cu.currency_cd,
    coalesce(bal.accounts_cnt, 0) AS accounts_cnt,
    coalesce(bal.accounts_balance_amt, 0) AS accounts_balance_amt,
    coalesce(cr.credits_cnt, 0) AS credits_cnt,
    coalesce(cr.credit_debt_amt, 0) AS credit_debt_amt,
    coalesce(dp.deposits_cnt, 0) AS deposits_cnt,
    coalesce(dp.deposit_amt, 0) AS deposit_amt,
    coalesce(rate.rate_per_unit_amt, case when cu.currency_cd = 'RUB' then 1 end) AS rate_per_unit_amt,
    round(coalesce(bal.accounts_balance_amt, 0) * coalesce(rate.rate_per_unit_amt, case when cu.currency_cd = 'RUB' then 1 end), 2) AS accounts_balance_rub_amt,
    round(coalesce(cr.credit_debt_amt, 0) * coalesce(rate.rate_per_unit_amt, case when cu.currency_cd = 'RUB' then 1 end), 2) AS credit_debt_rub_amt,
    round(coalesce(dp.deposit_amt, 0) * coalesce(rate.rate_per_unit_amt, case when cu.currency_cd = 'RUB' then 1 end), 2) AS deposit_rub_amt,
    round(
        (coalesce(bal.accounts_balance_amt, 0) + coalesce(dp.deposit_amt, 0) - coalesce(cr.credit_debt_amt, 0))
            * coalesce(rate.rate_per_unit_amt, case when cu.currency_cd = 'RUB' then 1 end),
        2
    ) AS net_position_rub_amt,
    '00000000-0000-0000-0000-000000000000' :: uuid AS source_system_id, -- ID системы-источника. Ссылка на dds.core.ref_source_system
    true AS is_active, -- Признак актуальности
    false AS is_deleted, -- Признак удаления записи в системе-источнике
    '1900-01-01 23:59:59.999' :: timestamp AS dwh_start_date, -- Дата начала действия записи
    '9999-12-31 23:59:59.999' :: timestamp AS dwh_end_date, -- Дата окончания действия записи
    '00000000-0000-0000-0000-000000000001' :: uuid AS etl_process_id -- ID ETL процесса. Ссылка на справочник ref_etl_process
FROM cur cu
LEFT JOIN bal
    ON bal.currency_cd = cu.currency_cd
LEFT JOIN cr
    ON cr.currency_cd = cu.currency_cd
LEFT JOIN dp
    ON dp.currency_cd = cu.currency_cd
LEFT JOIN rate
    ON rate.currency_cd = cu.currency_cd;

-- ============================================================
-- 9. v_credit_risk_summary — сводка кредитного риска по отделению и продукту (DM-view)
--    Источники (все внутри dm): ext_dds.credit_detail, ext_dds.branch_detail,
--                                ext_dds.product_detail
-- ============================================================
CREATE OR REPLACE VIEW core.v_credit_risk_summary AS
SELECT
    c.branch_cd,
    b.branch_name,
    c.product_cd,
    p.product_name,
    count(*) AS credits_cnt,
    sum(c.credit_amount_amt) AS total_credit_amt,
    sum(c.outstanding_debt_amt) AS total_outstanding_amt,
    sum(c.overdue_debt_amt) AS total_overdue_amt,
    count(*) FILTER (WHERE c.is_overdue_flg) AS overdue_credits_cnt,
    round(sum(c.overdue_debt_amt) / nullif(sum(c.outstanding_debt_amt), 0) * 100, 2) AS npl_ratio_pct,
    max(c.overdue_days) AS max_overdue_days,
    round(avg(c.debt_ratio_pct), 2) AS avg_debt_ratio_pct,
    round(avg(cs.behavior_score), 2) AS avg_client_behavior_score
FROM dm.ext_dds.credit_detail c
LEFT JOIN dm.ext_dds.branch_detail b
    ON b.branch_cd = c.branch_cd
LEFT JOIN dm.ext_dds.product_detail p
    ON p.product_cd = c.product_cd
LEFT JOIN dm.core.client_scoring_model cs
    ON cs.client_id = c.client_id
GROUP BY
    c.branch_cd,
    b.branch_name,
    c.product_cd,
    p.product_name;
