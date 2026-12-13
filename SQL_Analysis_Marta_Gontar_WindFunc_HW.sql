
--Task 1
-- CTE aggregates once per channel+customer; SUM() OVER (PARTITION BY ...) gives the
-- channel total without a self-join; ROW_NUMBER() gives exactly 5 rows per channel.
-- The top-5 filter is in the outer query, so channel_total still covers ALL customers.
WITH cust_sales AS (
    SELECT ch.channel_desc, s.cust_id, SUM(s.amount_sold) AS total
    FROM sh.sales s
    JOIN sh.channels ch ON ch.channel_id = s.channel_id
    GROUP BY ch.channel_desc, s.cust_id
),
ranked AS (
    SELECT channel_desc, cust_id, total,
           SUM(total) OVER (PARTITION BY channel_desc) AS channel_total,
           ROW_NUMBER() OVER (PARTITION BY channel_desc ORDER BY total DESC) AS rn
    FROM cust_sales
)
SELECT r.channel_desc,
       c.cust_last_name,
       c.cust_first_name,
       TO_CHAR(r.total, 'FM999999990.00') AS amount_sold,
       TO_CHAR(r.total / r.channel_total * 100, 'FM990.0000') || '%' AS sales_percentage
FROM ranked r
JOIN sh.customers c ON c.cust_id = r.cust_id
WHERE r.rn <= 5
ORDER BY r.channel_desc, r.total DESC;


-- Task 2
-- crosstab() pivots quarters into columns (as the task suggests); it needs tablefunc.
-- COALESCE turns missing quarters into 0 so YEAR_SUM is correct; formatting is done
-- in the outer query so the ordering uses the numeric value, not text.
CREATE EXTENSION IF NOT EXISTS tablefunc;

SELECT prod_name AS product_name,
       TO_CHAR(q1, 'FM999999990.00') AS q1,
       TO_CHAR(q2, 'FM999999990.00') AS q2,
       TO_CHAR(q3, 'FM999999990.00') AS q3,
       TO_CHAR(q4, 'FM999999990.00') AS q4,
       TO_CHAR(year_sum, 'FM999999990.00') AS year_sum
FROM (
    SELECT prod_name,
           COALESCE(q1, 0) AS q1, COALESCE(q2, 0) AS q2,
           COALESCE(q3, 0) AS q3, COALESCE(q4, 0) AS q4,
           COALESCE(q1, 0) + COALESCE(q2, 0) + COALESCE(q3, 0) + COALESCE(q4, 0) AS year_sum
    FROM crosstab(
        $$ SELECT p.prod_name, t.calendar_quarter_desc, SUM(s.amount_sold)
           FROM sh.sales s
           JOIN sh.products  p  ON p.prod_id    = s.prod_id
           JOIN sh.times     t  ON t.time_id    = s.time_id
           JOIN sh.customers c  ON c.cust_id    = s.cust_id
           JOIN sh.countries co ON co.country_id = c.country_id
           WHERE p.prod_category = 'Photo'
             AND co.country_region = 'Asia'
             AND t.calendar_year = 2000
           GROUP BY p.prod_name, t.calendar_quarter_desc
           ORDER BY 1, 2 $$,
        $$ VALUES ('2000-01'), ('2000-02'), ('2000-03'), ('2000-04') $$
    ) AS ct(prod_name text, q1 numeric, q2 numeric, q3 numeric, q4 numeric)
) x
ORDER BY x.year_sum DESC;


--Task 3
-- Rank customers separately per channel and year (RANK, so ties share a place),
-- so only purchases made in that channel count toward that channel's ranking.
-- HAVING COUNT(DISTINCT year) = 3 keeps customers in the top 300 in all three years.
WITH yearly AS (
    SELECT s.channel_id, s.cust_id, t.calendar_year, SUM(s.amount_sold) AS total
    FROM sh.sales s
    JOIN sh.times t ON t.time_id = s.time_id
    WHERE t.calendar_year IN (1998, 1999, 2001)
    GROUP BY s.channel_id, s.cust_id, t.calendar_year
),
ranked AS (
    SELECT channel_id, cust_id, calendar_year, total,
           RANK() OVER (PARTITION BY channel_id, calendar_year ORDER BY total DESC) AS rnk
    FROM yearly
)
SELECT ch.channel_desc,
       r.cust_id,
       c.cust_last_name,
       c.cust_first_name,
       TO_CHAR(SUM(r.total), 'FM999999990.00') AS amount_sold
FROM ranked r
JOIN sh.channels  ch ON ch.channel_id = r.channel_id
JOIN sh.customers c  ON c.cust_id     = r.cust_id
WHERE r.rnk <= 300
GROUP BY ch.channel_desc, r.cust_id, c.cust_last_name, c.cust_first_name
HAVING COUNT(DISTINCT r.calendar_year) = 3
ORDER BY ch.channel_desc, SUM(r.total) DESC;


--Task 4 
-- Conditional aggregation puts regions side by side (simple, no window needed).
SELECT t.calendar_month_desc,
       p.prod_category,
       TO_CHAR(SUM(CASE WHEN co.country_region = 'Americas' THEN s.amount_sold ELSE 0 END),
               'FM999999990.00') AS "Americas SALES",
       TO_CHAR(SUM(CASE WHEN co.country_region = 'Europe'   THEN s.amount_sold ELSE 0 END),
               'FM999999990.00') AS "Europe SALES"
FROM sh.sales s
JOIN sh.times     t  ON t.time_id     = s.time_id
JOIN sh.products  p  ON p.prod_id     = s.prod_id
JOIN sh.customers c  ON c.cust_id     = s.cust_id
JOIN sh.countries co ON co.country_id = c.country_id
WHERE t.calendar_month_desc IN ('2000-01', '2000-02', '2000-03')
  AND co.country_region IN ('Americas', 'Europe')
GROUP BY t.calendar_month_desc, p.prod_category
ORDER BY t.calendar_month_desc, p.prod_category;
