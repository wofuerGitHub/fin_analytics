WITH
parameters AS (
    SELECT
        ${symbol:sqlstring} AS symbol,
        CAST(${tax:raw} AS DECIMAL(10, 6)) AS tax_rate,
        (CAST(${bond:raw} AS DECIMAL(10, 6)))*(-1) AS bond_rate,
        CAST(${risk:raw} AS DECIMAL(10, 6)) AS risk_rate
),

latest_interest AS (
    SELECT vv.symbol, vv.interest, vv.`date`
    FROM fin.validation_value AS vv
    JOIN parameters AS p ON p.symbol = vv.symbol
    WHERE vv.interest IS NOT NULL
    ORDER BY vv.`date` DESC
    LIMIT 1
),

latest_quote_per AS (
    SELECT q.symbol, q.per, q.`date`
    FROM fin.eur_ts_quote AS q
    JOIN parameters AS p ON p.symbol = q.symbol
    WHERE q.per IS NOT NULL
    ORDER BY q.`date` DESC
    LIMIT 1
),

latest_quote_price AS (
    SELECT q.symbol, q.`close`, q.`date`
    FROM fin.eur_ts_quote AS q
    JOIN parameters AS p ON p.symbol = q.symbol
    WHERE q.`close` IS NOT NULL
    ORDER BY q.`date` DESC
    LIMIT 1
),

latest_fundamentals AS (
    SELECT f.symbol, f.bps, f.`date`
    FROM fin.eur_fun AS f
    JOIN parameters AS p ON p.symbol = f.symbol
    WHERE f.bps IS NOT NULL
    ORDER BY f.`date` DESC
    LIMIT 1
),

source_values AS (
    SELECT
        p.symbol,
        p.tax_rate,
        p.bond_rate,
        p.risk_rate,
        i.interest AS eps_growth,
        vb.per_mean,
        qp.per AS last_per,
        vb.pbr_mean,
        qprice.`close` AS last_price,
        f.bps AS last_bps,
        qprice.`close` / NULLIF(f.bps, 0) AS last_pbr,
        COALESCE(1 / NULLIF(vb.pdr_mean, 0), 0) AS dividend_rate
    FROM parameters AS p
    LEFT JOIN fin.validation_board AS vb ON vb.symbol = p.symbol
    LEFT JOIN latest_interest AS i ON i.symbol = p.symbol
    LEFT JOIN latest_quote_per AS qp ON qp.symbol = p.symbol
    LEFT JOIN latest_quote_price AS qprice ON qprice.symbol = p.symbol
    LEFT JOIN latest_fundamentals AS f ON f.symbol = p.symbol
),

metrics AS (
    SELECT
        symbol,
        COALESCE(eps_growth, 0) AS eps_growth,
        COALESCE(
            CASE
                WHEN per_mean > 0 AND last_per > 0
                THEN (POWER(per_mean / last_per, 1.0 / 7.0) - 1) * 100
            END,
            0
        ) AS per_interest,
        COALESCE(
            CASE
                WHEN pbr_mean > 0 AND last_pbr > 0
                THEN (POWER(pbr_mean / last_pbr, 1.0 / 7.0) - 1) * 100
            END,
            0
        ) AS pbr_interest,
        COALESCE(-dividend_rate * tax_rate * 100, 0) AS dividends,
        COALESCE(risk_rate * 100, 0) AS risk,
        COALESCE(bond_rate * 100, 0) AS bond
    FROM source_values
),

components AS (
    SELECT symbol, 1 AS sort_order, 'EPS growth' AS step, eps_growth AS delta
    FROM metrics
    UNION ALL
    SELECT symbol, 2, 'P/E normalization', per_interest
    FROM metrics
    UNION ALL
    SELECT symbol, 3, 'P/B normalization', pbr_interest
    FROM metrics
    UNION ALL
    SELECT symbol, 4, 'Dividends', dividends
    FROM metrics
    UNION ALL
    SELECT symbol, 5, 'Risk', -risk
    FROM metrics
    UNION ALL
    SELECT symbol, 6, 'Bond', bond
    FROM metrics
),

running_values AS (
    SELECT
        symbol,
        sort_order,
        step,
        delta,
        COALESCE(
            SUM(delta) OVER (
                PARTITION BY symbol
                ORDER BY sort_order
                ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING
            ),
            0
        ) AS value_before,
        SUM(delta) OVER (
            PARTITION BY symbol
            ORDER BY sort_order
            ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
        ) AS value_after
    FROM components
),

waterfall AS (
    SELECT
        symbol,
        sort_order,
        step,
        LEAST(value_before, value_after) AS base,
        GREATEST(delta, 0) AS increase,
        GREATEST(-delta, 0) AS decrease
    FROM running_values
    UNION ALL
    SELECT
        symbol,
        7 AS sort_order,
        'Expected return' AS step,
        0.0 AS base,
        GREATEST(SUM(delta), 0) AS increase,
        GREATEST(-SUM(delta), 0) AS decrease
    FROM components
    GROUP BY symbol
)

SELECT
    step,
    base,
    increase,
    decrease
FROM waterfall
ORDER BY sort_order;