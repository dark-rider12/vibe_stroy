-- ODS-слой (medallion: bronze). Новые банковские продукты: отделения, справочник
-- продуктов, кредиты физлиц, график платежей по кредитам, депозиты, начисления
-- процентов по депозитам, курсы валют ЦБ.
-- Все таблицы стыкуются с существующими по ключам:
--   client_id   -> core.crm_client(client_id)
--   contract_id -> core.abs_contract(contract_id)
--   account_id  -> core.abs_account(account_id)
--   product_cd  -> core.abs_product(product_cd)
--   branch_cd   -> core.abs_branch(branch_cd), core.crm_client_manager(branch_cd),
--                  core.abs_corp_credit(branch_cd)
-- Запускать в БД ods.

-- ============================================================
-- 0. Договоры под новые продукты (кредиты и депозиты)
--    Ключи: contract_id -> abs_contract; client_id -> crm_client
--    Блок идемпотентный: строки 105..116 удаляются перед вставкой.
-- ============================================================
DELETE FROM core.abs_contract WHERE contract_id BETWEEN 105 AND 116;

INSERT INTO core.abs_contract (contract_id, client_id, contract_number, contract_type, start_date, end_date, interest_rate, contract_status, source_system) VALUES
    (105, 1, 'ctr_1005', 'credit',  '2024-03-01', '2027-03-01', 19.90, 'active', 'core_bank'),
    (106, 2, 'ctr_1006', 'credit',  '2023-05-15', '2043-05-15',  9.80, 'active', 'core_bank'),
    (107, 3, 'ctr_1007', 'credit',  '2024-07-10', '2029-07-10', 15.50, 'active', 'core_bank'),
    (108, 4, 'ctr_1008', 'credit',  '2024-11-20', '2026-11-20', 22.50, 'active', 'core_bank'),
    (109, 3, 'ctr_1009', 'credit',  '2025-02-01', '2026-02-01', 26.00, 'active', 'core_bank'),
    (110, 1, 'ctr_1010', 'credit',  '2022-04-05', '2026-04-05', 16.80, 'closed', 'core_bank'),
    (111, 2, 'ctr_1011', 'deposit', '2024-02-15', '2025-02-15',  9.50, 'active', 'core_bank'),
    (112, 1, 'ctr_1012', 'deposit', '2024-08-01', '2025-02-01', 10.00, 'active', 'core_bank'),
    (113, 4, 'ctr_1013', 'deposit', '2024-05-20', '2025-05-20',  3.50, 'active', 'core_bank'),
    (114, 3, 'ctr_1014', 'deposit', '2024-12-01', '2025-03-01',  7.50, 'active', 'core_bank'),
    (115, 1, 'ctr_1015', 'deposit', '2024-01-15', '2027-01-15', 11.00, 'active', 'core_bank'),
    (116, 3, 'ctr_1016', 'deposit', '2023-06-01', '2024-06-01',  8.00, 'closed', 'core_bank');

-- ============================================================
-- 1. abs_branch — справочник отделений банка
--    JOIN: branch_cd -> crm_client_manager(branch_cd), abs_corp_credit(branch_cd)
-- ============================================================
DROP TABLE IF EXISTS core.abs_branch;
CREATE TABLE core.abs_branch (
    branch_cd      text      NOT NULL,
    branch_name    text      NOT NULL,
    branch_type_cd text      NOT NULL,
    city           text      NOT NULL,
    region         text      NOT NULL,
    address_txt    text      NOT NULL,
    open_date      date      NOT NULL,
    close_date     date,
    is_active_flg  boolean   NOT NULL DEFAULT true,
    source_system  text      NOT NULL DEFAULT 'abs_branch',
    load_dttm      timestamp NOT NULL DEFAULT now(),
    PRIMARY KEY (branch_cd)
);

INSERT INTO core.abs_branch (branch_cd, branch_name, branch_type_cd, city, region, address_txt, open_date, close_date) VALUES
    ('MSK001', 'Отделение «Тверское»',          'head',      'Москва',            'Москва',               'ул. Тверская, 12',               '2015-03-01', NULL),
    ('MSK002', 'Отделение «Арбат»',             'retail',    'Москва',            'Москва',               'ул. Новый Арбат, 5',             '2017-06-15', NULL),
    ('MSK003', 'Отделение «Сити»',              'corporate', 'Москва',            'Москва',               'Пресненская наб., 8',            '2019-09-01', NULL),
    ('SPB001', 'Отделение «Невский»',           'retail',    'Санкт-Петербург',   'Санкт-Петербург',      'Невский пр., 100',               '2016-02-10', NULL),
    ('SPB002', 'Отделение «Петроградское»',     'retail',    'Санкт-Петербург',   'Санкт-Петербург',      'Каменноостровский пр., 40',      '2020-11-20', NULL),
    ('NSK001', 'Отделение «Новосибирск-Центр»', 'regional',  'Новосибирск',       'Новосибирская область','Красный пр., 25',                '2018-04-05', NULL);

-- ============================================================
-- 2. abs_product — справочник банковских продуктов (кредиты, депозиты, карты, счета)
--    JOIN: product_cd -> abs_credit(product_cd), abs_deposit(product_cd)
-- ============================================================
DROP TABLE IF EXISTS core.abs_product;
CREATE TABLE core.abs_product (
    product_id      integer       NOT NULL,
    product_cd      text          NOT NULL,
    product_name    text          NOT NULL,
    product_group_cd text         NOT NULL,
    currency_cd     text          NOT NULL,
    rate_min_pct    numeric(6,2)  NOT NULL DEFAULT 0,
    rate_max_pct    numeric(6,2)  NOT NULL DEFAULT 0,
    term_min_months integer       NOT NULL DEFAULT 0,
    term_max_months integer       NOT NULL DEFAULT 0,
    amount_min_amt  numeric(18,2) NOT NULL DEFAULT 0,
    amount_max_amt  numeric(18,2) NOT NULL DEFAULT 0,
    is_active_flg   boolean       NOT NULL DEFAULT true,
    source_system   text          NOT NULL DEFAULT 'abs_product',
    load_dttm       timestamp     NOT NULL DEFAULT now(),
    PRIMARY KEY (product_id),
    UNIQUE (product_cd)
);

INSERT INTO core.abs_product (product_id, product_cd, product_name, product_group_cd, currency_cd, rate_min_pct, rate_max_pct, term_min_months, term_max_months, amount_min_amt, amount_max_amt) VALUES
    (1,  'CR_CONSUMER',    'Потребительский кредит «Просто деньги»', 'credit',  'RUB', 16.50, 24.90,   6,  60,      50000,   3000000),
    (2,  'CR_MORTGAGE',    'Ипотека «Своё жильё»',                  'credit',  'RUB',  8.90, 12.50,  60, 360,     500000,  20000000),
    (3,  'CR_AUTO',        'Автокредит «Драйв»',                    'credit',  'RUB', 14.00, 19.50,  12,  84,     300000,   6000000),
    (4,  'CR_OVERDRAFT_IND','Овердрафт к зарплатной карте',         'credit',  'RUB', 22.00, 29.00,   1,  12,       5000,    200000),
    (5,  'DEP_CLASSIC',    'Вклад «Классический»',                  'deposit', 'RUB',  7.50,  9.50,   3,  36,      10000,   5000000),
    (6,  'DEP_SAVING',     'Вклад «Копилка»',                       'deposit', 'RUB',  8.00, 10.00,   6,  24,       1000,   1000000),
    (7,  'DEP_FX_USD',     'Вклад мультивалютный (USD)',            'deposit', 'USD',  1.50,  3.50,   6,  24,        500,    100000),
    (8,  'DEP_INVEST',     'Вклад «Инвестиционный»',                'deposit', 'RUB',  9.00, 11.00,  12,  36,     100000,  10000000),
    (9,  'CARD_DEBIT',     'Дебетовая карта «Мир Комфорт»',         'card',    'RUB',  0.00,  0.00,  12,  60,          0,         0),
    (10, 'ACC_SETTLE',     'Расчётный счёт',                        'account', 'RUB',  0.00,  0.00,   1, 120,          0,         0);

-- ============================================================
-- 3. abs_credit — кредиты физлиц (розница)
--    JOIN: credit_id -> abs_credit_payment_schedule(credit_id)
--          contract_id -> abs_contract(contract_id)
--          client_id   -> crm_client(client_id)
--          product_cd  -> abs_product(product_cd)
--          branch_cd   -> abs_branch(branch_cd)
-- ============================================================
DROP TABLE IF EXISTS core.abs_credit;
CREATE TABLE core.abs_credit (
    credit_id            bigint        NOT NULL,
    contract_id          bigint        NOT NULL,
    client_id            bigint        NOT NULL,
    product_cd           text          NOT NULL,
    credit_amount_amt    numeric(18,2) NOT NULL,
    currency_cd          text          NOT NULL,
    interest_rate        numeric(6,2)  NOT NULL,
    credit_term_months   integer       NOT NULL,
    monthly_payment_amt  numeric(18,2) NOT NULL,
    disbursement_date    date          NOT NULL,
    first_payment_date   date          NOT NULL,
    maturity_date        date          NOT NULL,
    outstanding_debt_amt numeric(18,2) NOT NULL,
    overdue_debt_amt     numeric(18,2) NOT NULL,
    overdue_days         integer       NOT NULL,
    contract_status_cd   text          NOT NULL,
    branch_cd            text          NOT NULL,
    manager_full_name    text,
    source_system        text          NOT NULL DEFAULT 'abs_credit',
    load_dttm            timestamp     NOT NULL DEFAULT now(),
    PRIMARY KEY (credit_id)
);

INSERT INTO core.abs_credit (credit_id, contract_id, client_id, product_cd, credit_amount_amt, currency_cd, interest_rate, credit_term_months, monthly_payment_amt, disbursement_date, first_payment_date, maturity_date, outstanding_debt_amt, overdue_debt_amt, overdue_days, contract_status_cd, branch_cd, manager_full_name) VALUES
    (101, 105, 1, 'CR_CONSUMER',     500000.00, 'RUB', 19.90,  36, 18500.00, '2024-03-01', '2024-04-01', '2027-03-01',  312000.00,     0.00,  0, 'active', 'MSK001', 'Иванова Ольга Петровна'),
    (102, 106, 2, 'CR_MORTGAGE',    6500000.00, 'RUB',  9.80, 240, 62000.00, '2023-05-15', '2023-06-15', '2043-05-15', 5980000.00,     0.00,  0, 'active', 'SPB001', 'Соколов Дмитрий Андреевич'),
    (103, 107, 3, 'CR_AUTO',        1200000.00, 'RUB', 15.50,  60, 28900.00, '2024-07-10', '2024-08-10', '2029-07-10', 1015000.00,     0.00,  0, 'active', 'MSK002', 'Козлова Мария Сергеевна'),
    (104, 108, 4, 'CR_CONSUMER',     300000.00, 'RUB', 22.50,  24, 15600.00, '2024-11-20', '2024-12-20', '2026-11-20',  185000.00,  4200.00, 12, 'active', 'NSK001', 'Морозов Павел Игоревич'),
    (105, 109, 3, 'CR_OVERDRAFT_IND', 150000.00,'RUB', 26.00,  12,  1885.00, '2025-02-01', '2025-03-01', '2026-02-01',   87000.00,     0.00,  0, 'active', 'MSK002', 'Козлова Мария Сергеевна'),
    (106, 110, 1, 'CR_AUTO',         900000.00, 'RUB', 16.80,  48, 22300.00, '2022-04-05', '2022-05-05', '2026-04-05',       0.00,     0.00,  0, 'closed', 'MSK001', 'Иванова Ольга Петровна');

-- ============================================================
-- 4. abs_credit_payment_schedule — график платежей по кредитам
--    JOIN: credit_id -> abs_credit(credit_id)
-- ============================================================
DROP TABLE IF EXISTS core.abs_credit_payment_schedule;
CREATE TABLE core.abs_credit_payment_schedule (
    schedule_id       bigint        NOT NULL,
    credit_id         bigint        NOT NULL,
    payment_no        integer       NOT NULL,
    due_date          date          NOT NULL,
    principal_amt     numeric(18,2) NOT NULL,
    interest_amt      numeric(18,2) NOT NULL,
    penalty_amt       numeric(18,2) NOT NULL DEFAULT 0,
    paid_amt          numeric(18,2),
    paid_date         date,
    payment_status_cd text          NOT NULL,
    source_system     text          NOT NULL DEFAULT 'abs_credit',
    load_dttm         timestamp     NOT NULL DEFAULT now(),
    PRIMARY KEY (schedule_id)
);

INSERT INTO core.abs_credit_payment_schedule (schedule_id, credit_id, payment_no, due_date, principal_amt, interest_amt, penalty_amt, paid_amt, paid_date, payment_status_cd) VALUES
    (5001, 101, 31, '2026-07-01', 13850.00, 4650.00,  0.00, 18500.00, '2026-07-01', 'paid'),
    (5002, 101, 32, '2026-08-01', 14020.00, 4480.00,  0.00, 18500.00, '2026-08-03', 'paid'),
    (5003, 101, 33, '2026-09-01', 14190.00, 4310.00,  0.00, 18500.00, '2026-09-01', 'paid'),
    (5004, 101, 34, '2026-10-01', 14360.00, 4140.00,  0.00, 18500.00, '2026-10-01', 'paid'),
    (5005, 101, 35, '2026-11-01', 14530.00, 3970.00,  0.00, 18500.00, '2026-11-05', 'paid'),
    (5006, 101, 36, '2026-12-01', 14700.00, 3800.00,  0.00,     NULL,        NULL, 'pending'),
    (5007, 102, 43, '2026-07-15', 10200.00, 51800.00, 0.00, 62000.00, '2026-07-15', 'paid'),
    (5008, 102, 44, '2026-08-15', 10330.00, 51670.00, 0.00, 62000.00, '2026-08-15', 'paid'),
    (5009, 102, 45, '2026-09-15', 10460.00, 51540.00, 0.00, 62000.00, '2026-09-15', 'paid'),
    (5010, 102, 46, '2026-10-15', 10590.00, 51410.00, 0.00, 62000.00, '2026-10-17', 'paid'),
    (5011, 102, 47, '2026-11-15', 10720.00, 51280.00, 0.00, 62000.00, '2026-11-15', 'paid'),
    (5012, 102, 48, '2026-12-15', 10850.00, 51150.00, 0.00,     NULL,        NULL, 'pending'),
    (5013, 103, 29, '2026-07-10', 16800.00, 12100.00, 0.00, 28900.00, '2026-07-10', 'paid'),
    (5014, 103, 30, '2026-08-10', 17020.00, 11880.00, 0.00, 28900.00, '2026-08-10', 'paid'),
    (5015, 103, 31, '2026-09-10', 17240.00, 11660.00, 0.00, 28900.00, '2026-09-10', 'paid'),
    (5016, 103, 32, '2026-10-10', 17460.00, 11440.00, 0.00, 28900.00, '2026-10-10', 'paid'),
    (5017, 103, 33, '2026-11-10', 17680.00, 11220.00, 0.00, 28900.00, '2026-11-10', 'paid'),
    (5018, 103, 34, '2026-12-10', 17900.00, 11000.00, 0.00,     NULL,        NULL, 'pending'),
    (5019, 104, 22, '2026-09-20', 11000.00,  4600.00, 0.00, 15600.00, '2026-09-20', 'paid'),
    (5020, 104, 23, '2026-10-20', 11200.00,  4400.00, 0.00, 15600.00, '2026-10-28', 'paid'),
    (5021, 104, 24, '2026-11-20', 11400.00,  4200.00, 210.00, 0.00,        NULL, 'overdue'),
    (5022, 104, 25, '2026-12-20', 11600.00,  4000.00, 0.00,     NULL,        NULL, 'pending'),
    (5023, 105,  1, '2026-11-01', 70000.00,  1510.00, 0.00, 71510.00, '2026-11-01', 'paid'),
    (5024, 105,  2, '2026-12-01',     0.00,  1885.00, 0.00,  1885.00, '2026-12-01', 'paid'),
    (5025, 106, 48, '2026-04-05', 45000.00,   630.00, 0.00, 45630.00, '2026-04-05', 'paid');

-- ============================================================
-- 5. abs_deposit — депозиты (срочные, до востребования, накопительные)
--    JOIN: deposit_id -> abs_deposit_accrual(deposit_id)
--          contract_id -> abs_contract(contract_id)
--          client_id   -> crm_client(client_id)
--          account_id  -> abs_account(account_id)
--          product_cd  -> abs_product(product_cd)
--          branch_cd   -> abs_branch(branch_cd)
-- ============================================================
DROP TABLE IF EXISTS core.abs_deposit;
CREATE TABLE core.abs_deposit (
    deposit_id         bigint        NOT NULL,
    contract_id        bigint        NOT NULL,
    client_id          bigint        NOT NULL,
    account_id         bigint,
    product_cd         text          NOT NULL,
    deposit_type_cd    text          NOT NULL,
    amount_amt         numeric(18,2) NOT NULL,
    currency_cd        text          NOT NULL,
    interest_rate      numeric(6,2)  NOT NULL,
    term_months        integer       NOT NULL,
    open_date          date          NOT NULL,
    maturity_date      date          NOT NULL,
    close_date         date,
    capitalization_flg boolean       NOT NULL DEFAULT false,
    deposit_status_cd  text          NOT NULL,
    interest_paid_amt  numeric(18,2) NOT NULL DEFAULT 0,
    branch_cd          text          NOT NULL,
    source_system      text          NOT NULL DEFAULT 'abs_deposit',
    load_dttm          timestamp     NOT NULL DEFAULT now(),
    PRIMARY KEY (deposit_id)
);

INSERT INTO core.abs_deposit (deposit_id, contract_id, client_id, account_id, product_cd, deposit_type_cd, amount_amt, currency_cd, interest_rate, term_months, open_date, maturity_date, close_date, capitalization_flg, deposit_status_cd, interest_paid_amt, branch_cd) VALUES
    (201, 111, 2, 10002, 'DEP_CLASSIC', 'term',    300000.00, 'RUB',  9.50, 12, '2024-02-15', '2025-02-15', NULL,         false, 'active',  28500.00, 'SPB001'),
    (202, 112, 1, 10001, 'DEP_SAVING',  'term',    150000.00, 'RUB', 10.00,  6, '2024-08-01', '2025-02-01', NULL,         true,  'active',   7500.00, 'MSK001'),
    (203, 113, 4, 10004, 'DEP_FX_USD',  'term',      5000.00, 'USD',  3.50, 12, '2024-05-20', '2025-05-20', NULL,         false, 'active',    175.00, 'NSK001'),
    (204, 114, 3, 10003, 'DEP_CLASSIC', 'demand',   50000.00, 'RUB',  7.50,  3, '2024-12-01', '2025-03-01', NULL,         false, 'active',    312.50, 'MSK002'),
    (205, 115, 1, 10001, 'DEP_INVEST',  'term',   1000000.00, 'RUB', 11.00, 36, '2024-01-15', '2027-01-15', NULL,         true,  'active', 110000.00, 'MSK003'),
    (206, 116, 3, 10003, 'DEP_SAVING',  'savings',  20000.00, 'RUB',  8.00, 12, '2023-06-01', '2024-06-01', '2024-06-01', false, 'closed',   1600.00, 'MSK002');

-- ============================================================
-- 6. abs_deposit_accrual — начисления процентов по депозитам
--    JOIN: deposit_id -> abs_deposit(deposit_id)
-- ============================================================
DROP TABLE IF EXISTS core.abs_deposit_accrual;
CREATE TABLE core.abs_deposit_accrual (
    accrual_id    bigint        NOT NULL,
    deposit_id    bigint        NOT NULL,
    accrual_date  date          NOT NULL,
    accrual_amt   numeric(18,2) NOT NULL,
    paid_flg      boolean       NOT NULL DEFAULT false,
    source_system text          NOT NULL DEFAULT 'abs_deposit',
    load_dttm     timestamp     NOT NULL DEFAULT now(),
    PRIMARY KEY (accrual_id)
);

INSERT INTO core.abs_deposit_accrual (accrual_id, deposit_id, accrual_date, accrual_amt, paid_flg) VALUES
    (7001, 201, '2026-09-30',  2375.00, true),
    (7002, 201, '2026-10-31',  2375.00, true),
    (7003, 201, '2026-11-30',  2375.00, false),
    (7004, 202, '2026-09-30',  1250.00, true),
    (7005, 202, '2026-10-31',  1250.00, true),
    (7006, 202, '2026-11-30',  1250.00, false),
    (7007, 203, '2026-10-31',    14.58, true),
    (7008, 203, '2026-11-30',    14.58, false),
    (7009, 204, '2026-11-30',   312.50, false),
    (7010, 205, '2026-11-30',  9166.67, false),
    (7011, 206, '2024-05-31',   133.33, true);

-- ============================================================
-- 7. abs_currency_rate — курсы валют ЦБ РФ
--    JOIN: currency_cd -> abs_account(currency_cd), abs_deposit(currency_cd)
-- ============================================================
DROP TABLE IF EXISTS core.abs_currency_rate;
CREATE TABLE core.abs_currency_rate (
    rate_date     date          NOT NULL,
    currency_cd   text          NOT NULL,
    nominal       integer       NOT NULL DEFAULT 1,
    rate_amt      numeric(18,6) NOT NULL,
    source_system text          NOT NULL DEFAULT 'cbr',
    load_dttm     timestamp     NOT NULL DEFAULT now(),
    PRIMARY KEY (rate_date, currency_cd)
);

INSERT INTO core.abs_currency_rate (rate_date, currency_cd, nominal, rate_amt) VALUES
    ('2026-11-27', 'USD', 1, 92.450000),
    ('2026-11-28', 'USD', 1, 92.810000),
    ('2026-11-29', 'USD', 1, 93.120000),
    ('2026-11-30', 'USD', 1, 92.760000),
    ('2026-12-01', 'USD', 1, 93.050000),
    ('2026-11-27', 'EUR', 1, 101.320000),
    ('2026-11-28', 'EUR', 1, 101.780000),
    ('2026-11-29', 'EUR', 1, 102.140000),
    ('2026-11-30', 'EUR', 1, 101.650000),
    ('2026-12-01', 'EUR', 1, 101.990000),
    ('2026-11-27', 'CNY', 1, 12.940000),
    ('2026-11-28', 'CNY', 1, 12.980000),
    ('2026-11-29', 'CNY', 1, 13.020000),
    ('2026-11-30', 'CNY', 1, 12.960000),
    ('2026-12-01', 'CNY', 1, 13.010000);
