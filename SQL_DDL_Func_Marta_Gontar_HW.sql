CREATE SCHEMA IF NOT EXISTS core;


-- Task 1: current-quarter revenue by category.
-- date_trunc('quarter', LOCALTIMESTAMP) gives the start of the current
-- quarter; adding three months gives its exclusive end. The filter uses
-- full timestamps, so the year is fixed as well as the quarter.
-- INNER JOINs start from payments, so categories without sales have no row.
-- HAVING removes groups whose total revenue is zero.
-- The database contains 2017 payments only, so an empty view in 2026
-- is expected. It is verified against the function (Task 2) in the tests.
CREATE OR REPLACE VIEW public.sales_revenue_by_category_qtr AS
SELECT  c.name::text          AS category,
        SUM(p.amount)         AS total_sales_revenue
FROM    public.payment       p
JOIN    public.rental        r  ON r.rental_id    = p.rental_id
JOIN    public.inventory     i  ON i.inventory_id = r.inventory_id
JOIN    public.film_category fc ON fc.film_id     = i.film_id
JOIN    public.category      c  ON c.category_id  = fc.category_id
WHERE   p.payment_date >= date_trunc('quarter', LOCALTIMESTAMP)
  AND   p.payment_date <  date_trunc('quarter', LOCALTIMESTAMP) + INTERVAL '3 months'
GROUP BY c.category_id, c.name
HAVING  SUM(p.amount) > 0;

-- =====================================================================
-- Task 2: the date parameter identifies both quarter and year and makes
-- historical periods testable. It defaults to today, matching the view.
-- There is no separate quarter number, so quarter 0 or 5 cannot be passed;
-- PostgreSQL rejects an invalid date before the function runs.
-- NULL or a period with no payments returns zero rows.
-- The function only reads data, so it is marked PARALLEL SAFE.

CREATE OR REPLACE FUNCTION public.get_sales_revenue_by_category_qtr(
        p_date date DEFAULT CURRENT_DATE)
RETURNS TABLE (category text, total_sales_revenue numeric)
LANGUAGE sql
STABLE
PARALLEL SAFE
AS $$
    SELECT  c.name::text, SUM(p.amount)
    FROM    public.payment       p
    JOIN    public.rental        r  ON r.rental_id    = p.rental_id
    JOIN    public.inventory     i  ON i.inventory_id = r.inventory_id
    JOIN    public.film_category fc ON fc.film_id     = i.film_id
    JOIN    public.category      c  ON c.category_id  = fc.category_id
    WHERE   p.payment_date >= date_trunc('quarter', p_date::timestamp)
      AND   p.payment_date <  date_trunc('quarter', p_date::timestamp) + INTERVAL '3 months'
    GROUP BY c.category_id, c.name
    HAVING  SUM(p.amount) > 0;
$$;

-- Task 3: popularity = rental count by customers living in each country.
-- ROW_NUMBER selects one film per country. Ties are resolved by title and
-- then film_id, so the result is stable. Input is case-insensitive;
-- duplicate names are returned once. NULL or an empty array raises an
-- exception.
-- A country that does not exist or has no rentals returns a row with
-- 'No data found' AND raises a NOTICE (one notice per such country).
CREATE OR REPLACE FUNCTION core.most_popular_films_by_countries(p_countries text[])
RETURNS TABLE (country text, film text, rating text, language text,
               length integer, release_year integer)
LANGUAGE plpgsql
STABLE
PARALLEL SAFE
AS $$
#variable_conflict use_column
DECLARE
    v_rec record;
BEGIN
    IF p_countries IS NULL OR cardinality(p_countries) = 0 THEN
        RAISE EXCEPTION 'p_countries must be a non-empty array of country names';
    END IF;

    FOR v_rec IN
        WITH req AS (
            SELECT DISTINCT ON (lower(btrim(x)))
                   btrim(x) AS requested, lower(btrim(x)) AS k
            FROM   unnest(p_countries) AS x
            WHERE  x IS NOT NULL AND btrim(x) <> ''
            ORDER  BY lower(btrim(x))
        ),
        cnt AS (
            SELECT req.k, co.country AS country_name, f.film_id, COUNT(*) AS rentals
            FROM   req
            JOIN   public.country   co ON lower(co.country) = req.k
            JOIN   public.city      ci ON ci.country_id  = co.country_id
            JOIN   public.address   a  ON a.city_id      = ci.city_id
            JOIN   public.customer  cu ON cu.address_id  = a.address_id
            JOIN   public.rental    r  ON r.customer_id  = cu.customer_id
            JOIN   public.inventory i  ON i.inventory_id = r.inventory_id
            JOIN   public.film      f  ON f.film_id      = i.film_id
            GROUP  BY req.k, co.country, f.film_id
        ),
        ranked AS (
            SELECT cnt.k, cnt.country_name, cnt.film_id,
                   ROW_NUMBER() OVER (PARTITION BY cnt.k
                                      ORDER BY cnt.rentals DESC, f.title, f.film_id) AS rn
            FROM   cnt
            JOIN   public.film f ON f.film_id = cnt.film_id
        )
        SELECT  COALESCE(rk.country_name, req.requested)::text AS c,
                f.title::text                                  AS t,
                f.rating::text                                 AS rt,
                btrim(l.name::text)                            AS lang,
                f.length::integer                              AS len,
                f.release_year::integer                        AS ry,
                (rk.film_id IS NULL)                           AS missing
        FROM    req
        LEFT JOIN ranked rk ON rk.k = req.k AND rk.rn = 1
        LEFT JOIN public.film     f ON f.film_id     = rk.film_id
        LEFT JOIN public.language l ON l.language_id = f.language_id
        ORDER BY 1
    LOOP
        IF v_rec.missing THEN
            RAISE NOTICE 'Invalid parameter: country "%" does not exist or has no rentals',
                         v_rec.c;
            country      := v_rec.c;
            film         := 'No data found';
            rating       := NULL;
            language     := NULL;
            length       := NULL;
            release_year := NULL;
        ELSE
            country      := v_rec.c;
            film         := v_rec.t;
            rating       := v_rec.rt;
            language     := v_rec.lang;
            length       := v_rec.len;
            release_year := v_rec.ry;
        END IF;
        RETURN NEXT;
    END LOOP;
END;
$$;

-- Task 4: ILIKE performs case-insensitive pattern matching; percent matches
-- any number of characters and underscore matches one character.
-- Every in-stock film produces one row; row_num is a plain counter
-- (no window function), incremented in a FOR loop with RETURN NEXT.
-- rental_date is timestamptz, matching rental.rental_date.
-- If no matching film is in stock, a NOTICE is raised and one message row
-- is returned. NULL or blank input raises an exception.
-- A leading percent can require scanning film titles; a trigram index can
-- help on a larger database. EXISTS checks stock only for matched titles.

CREATE OR REPLACE FUNCTION core.films_in_stock_by_title(p_title_pattern text)
RETURNS TABLE (row_num integer, film_title text, language text,
               customer_name text, rental_date timestamptz)
LANGUAGE plpgsql
STABLE
PARALLEL SAFE
AS $$
#variable_conflict use_column
DECLARE
    v_rec record;
    v_n   integer := 0;
BEGIN
    IF p_title_pattern IS NULL OR btrim(p_title_pattern) = '' THEN
        RAISE EXCEPTION 'Title pattern must not be NULL or empty (example: ''%%love%%'')';
    END IF;

    FOR v_rec IN
        SELECT  f.title::text                                AS t,
                btrim(l.name::text)                          AS lang,
                (cu.first_name || ' ' || cu.last_name)::text AS cust,
                lr.rental_date                               AS rd
        FROM    public.film f
        JOIN    public.language l ON l.language_id = f.language_id
        LEFT JOIN LATERAL (
                SELECT r.rental_date, r.customer_id
                FROM   public.rental r
                JOIN   public.inventory i ON i.inventory_id = r.inventory_id
                WHERE  i.film_id = f.film_id
                ORDER  BY r.rental_date DESC
                LIMIT  1) lr ON TRUE
        LEFT JOIN public.customer cu ON cu.customer_id = lr.customer_id
        WHERE   f.title ILIKE p_title_pattern
          AND   EXISTS (
                  SELECT 1 FROM public.inventory i
                  WHERE  i.film_id = f.film_id
                    AND  NOT EXISTS (SELECT 1 FROM public.rental r
                                     WHERE r.inventory_id = i.inventory_id
                                       AND r.return_date IS NULL))
        ORDER BY f.title, f.film_id
    LOOP
        v_n           := v_n + 1;
        row_num       := v_n;
        film_title    := v_rec.t;
        language      := v_rec.lang;
        customer_name := v_rec.cust;
        rental_date   := v_rec.rd;
        RETURN NEXT;
    END LOOP;

    IF v_n = 0 THEN
        RAISE NOTICE 'No film matching % is in stock', p_title_pattern;
        row_num       := 1;
        film_title    := 'Film not found in stock: ' || p_title_pattern;
        language      := NULL;
        customer_name := NULL;
        rental_date   := NULL;
        RETURN NEXT;
    END IF;
END;
$$;

-- Task 5: the film ID is generated by the column default (the sequence
-- behind film.film_id) and read back with RETURNING, so it does not depend
-- on pg_get_serial_sequence (which returns NULL when the sequence is not
-- owned by the column).
-- The title check ignores case and surrounding spaces; an advisory lock
-- prevents concurrent calls from inserting the same title. Existing titles
-- raise an exception. The language is looked up by name and must exist.
-- Release year and language are optional. Defaults are the current year
-- and Klingon. The setup below adds Klingon only when it is missing.
-- Any failed insert raises an exception; the statement is rolled back, so
-- no partially inserted film remains. The table trigger handles fulltext.
-- The function writes data, so it stays PARALLEL UNSAFE (the default).

INSERT INTO public.language (name)
SELECT 'Klingon'
WHERE  NOT EXISTS (SELECT 1 FROM public.language WHERE lower(name::text) = 'klingon');

CREATE OR REPLACE FUNCTION core.new_movie(
        p_title        text,
        p_release_year integer DEFAULT EXTRACT(YEAR FROM CURRENT_DATE)::integer,
        p_language     text    DEFAULT 'Klingon')
RETURNS integer
LANGUAGE plpgsql
PARALLEL UNSAFE
AS $$
DECLARE
    v_title       text := btrim(p_title);
    v_language_id integer;
    v_film_id     integer;
BEGIN
    IF v_title IS NULL OR v_title = '' THEN
        RAISE EXCEPTION 'Movie title must not be NULL or empty';
    END IF;
    IF p_release_year IS NULL OR p_release_year NOT BETWEEN 1901 AND 2155 THEN
        RAISE EXCEPTION 'Release year % is invalid (allowed 1901..2155)', p_release_year;
    END IF;
    IF p_language IS NULL OR btrim(p_language) = '' THEN
        RAISE EXCEPTION 'Language must not be NULL or empty';
    END IF;

    PERFORM pg_advisory_xact_lock(hashtext('core.new_movie:' || lower(v_title)));

    SELECT l.language_id INTO v_language_id
    FROM   public.language l
    WHERE  lower(l.name::text) = lower(btrim(p_language));

    IF v_language_id IS NULL THEN
        RAISE EXCEPTION 'Language "%" does not exist in table language', p_language;
    END IF;

    IF EXISTS (SELECT 1 FROM public.film f WHERE lower(f.title) = lower(v_title)) THEN
        RAISE EXCEPTION 'Movie "%" already exists in table film', v_title;
    END IF;

    INSERT INTO public.film (title, language_id, release_year,
                             rental_duration, rental_rate, replacement_cost)
    VALUES (v_title, v_language_id, p_release_year, 3, 4.99, 19.99)
    RETURNING film_id INTO v_film_id;

    RETURN v_film_id;
EXCEPTION
    WHEN unique_violation THEN
        RAISE EXCEPTION 'Could not insert "%": duplicate key (%)', v_title, SQLERRM;
    WHEN raise_exception THEN
        RAISE;
    WHEN OTHERS THEN
        RAISE EXCEPTION 'Insert of movie "%" failed: %', v_title, SQLERRM;
END;
$$;

-- TESTS

--  Tasks 1 and 2 
-- Valid: today's function result must match the current-quarter view.
-- Expected: 0 rows (the two results are identical; both are empty in 2026
-- because the database only holds 2017 payments).
SELECT * FROM public.sales_revenue_by_category_qtr
EXCEPT
SELECT * FROM public.get_sales_revenue_by_category_qtr(CURRENT_DATE);

-- Valid historical period (2017 Q1).
-- Expected: one row per category that had payments in Jan-Mar 2017,
-- each with total_sales_revenue > 0, sorted by category.
SELECT * FROM public.get_sales_revenue_by_category_qtr(DATE '2017-02-15')
ORDER BY category;

-- Cross-check of the 2017 Q1 result with a plain query on fixed dates.
-- Expected: 0 rows (the function and the plain query agree).
SELECT * FROM public.get_sales_revenue_by_category_qtr(DATE '2017-02-15')
EXCEPT
SELECT c.name::text, SUM(p.amount)
FROM   public.payment p
JOIN   public.rental r        ON r.rental_id    = p.rental_id
JOIN   public.inventory i     ON i.inventory_id = r.inventory_id
JOIN   public.film_category fc ON fc.film_id    = i.film_id
JOIN   public.category c      ON c.category_id  = fc.category_id
WHERE  p.payment_date >= TIMESTAMP '2017-01-01'
  AND  p.payment_date <  TIMESTAMP '2017-04-01'
GROUP BY c.category_id, c.name
HAVING SUM(p.amount) > 0;

-- Edge cases. Expected: no rows for both.
SELECT * FROM public.get_sales_revenue_by_category_qtr(DATE '1999-01-01');
SELECT * FROM public.get_sales_revenue_by_category_qtr(NULL);

-- Data that must not appear in the current-quarter view: a payment dated
-- 2017-02-15, or a category with no current-quarter payment.

--  Task 3 
-- Valid call. Expected: 2 rows, one most-rented film for Brazil and one
-- for Japan, with rating, language, length and release_year filled in.
SELECT * FROM core.most_popular_films_by_countries(ARRAY['Brazil', 'japan']);

-- Edge call: unknown country. Expected: Brazil row + a row
-- ('Atlantis', 'No data found', NULLs) and the NOTICE
-- 'Invalid parameter: country "Atlantis" does not exist or has no rentals'.
SELECT * FROM core.most_popular_films_by_countries(ARRAY['Brazil', 'Atlantis']);

-- Invalid call. Expected: ERROR 'p_countries must be a non-empty array of country names'.
SELECT * FROM core.most_popular_films_by_countries(NULL);

--Task 4
-- Valid call. Expected: one row per in-stock film whose title contains
-- 'love', row_num 1, 2, 3 ... ordered by title, with language, the last
-- customer and the last rental_date (timestamptz).
SELECT * FROM core.films_in_stock_by_title('%love%');

-- Edge call: nothing matches. Expected: 1 row
-- (1, 'Film not found in stock: %zzzz%', NULL, NULL, NULL)
-- and the NOTICE 'No film matching %zzzz% is in stock'.
SELECT * FROM core.films_in_stock_by_title('%zzzz%');

-- Invalid call. Expected: ERROR 'Title pattern must not be NULL or empty ...'.
SELECT * FROM core.films_in_stock_by_title('   ');

--  Task 5 
-- The valid test inserts a row and removes it afterwards.
-- Expected NOTICEs: 'Inserted film_id=<n> -> (...)', then two
-- 'Expected error: ...' lines (duplicate title, unknown language).
DO $$
DECLARE v_id integer;
BEGIN
    v_id := core.new_movie('Test Movie For Homework');
    RAISE NOTICE 'Inserted film_id=% -> %', v_id,
        (SELECT row(title, rental_rate, rental_duration, replacement_cost, release_year)
         FROM public.film WHERE film_id = v_id);

    BEGIN
        PERFORM core.new_movie('TEST MOVIE FOR HOMEWORK');
    EXCEPTION WHEN OTHERS THEN RAISE NOTICE 'Expected error: %', SQLERRM; END;

    BEGIN
        PERFORM core.new_movie('Another Test Movie', 2020, 'Elvish-XYZ');
    EXCEPTION WHEN OTHERS THEN RAISE NOTICE 'Expected error: %', SQLERRM; END;

    DELETE FROM public.film WHERE film_id = v_id;
END $$;
SELECT * FROM public.get_sales_revenue_by_category_qtr(NULL);

-- Example of data that must not appear in the current-quarter view:
-- a payment dated 2007-02-15, or a category with no current-quarter payment.
