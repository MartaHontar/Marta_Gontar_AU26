        RAISE EXCEPTION 'Buyer and seller must be different clients (both are "%")', p_buyer_email;
    END IF;

    SELECT e.id INTO v_employee_id FROM agency.employee e WHERE UPPER(e.name_surname) = UPPER(p_employee_name);
    IF v_employee_id IS NULL THEN
        RAISE EXCEPTION 'Employee "%" was not found', p_employee_name;
    END IF;

    SELECT t.id INTO v_transaction_id
    FROM   agency.transactions t
    WHERE  t.property_id = v_property_id
      AND  t.buyer_client_id = v_buyer_id
      AND  t.seller_client_id = v_seller_id;
    IF v_transaction_id IS NOT NULL THEN
        RETURN format('Transaction %s already exists for this property, buyer and seller; nothing was inserted',
                      v_transaction_id);
    END IF;

    IF p_documentation_details IS NOT NULL THEN
        SELECT d.id INTO v_doc_id FROM agency.documentation d
        WHERE  UPPER(d.details) = UPPER(p_documentation_details);
        IF v_doc_id IS NULL THEN
            INSERT INTO agency.documentation (details)
            VALUES (p_documentation_details)
            RETURNING id INTO v_doc_id;
        END IF;
    END IF;

    INSERT INTO agency.transactions
          (property_id, buyer_client_id, seller_client_id, employee_id,
           additional_expenses, commission, documentation_id, status, transaction_date)
    VALUES (v_property_id, v_buyer_id, v_seller_id, v_employee_id,
            p_additional_expenses, p_commission, v_doc_id, p_status, p_transaction_date)
    RETURNING id INTO v_transaction_id;

    INSERT INTO agency.clients_transactions (client_id, transaction_id)
    SELECT v.client_id, v_transaction_id
    FROM   (VALUES (v_buyer_id), (v_seller_id)) AS v(client_id)
    ON CONFLICT (client_id, transaction_id) DO NOTHING;

    RETURN format('Transaction %s added: %s (%s), status %s, date %s',
                  v_transaction_id, p_address_line1, p_neighborhood_name, p_status, p_transaction_date);
END;
$$;

SELECT agency.fn_update_property_column(
           (SELECT p.id FROM agency.property p WHERE UPPER(p.address_line1) = '41 ZAMKOVA ST'),
           'description',
           'Three-bedroom house with a view of the castle, recently renovated.');

SELECT agency.fn_update_property_column(
           (SELECT p.id FROM agency.property p WHERE UPPER(p.address_line1) = '41 ZAMKOVA ST'),
           'num_carspaces',
           '2');

SELECT agency.fn_add_transaction(
           '22 Sichovykh Striltsiv St', 'Pechersk',
           'andrii.shevchenko@example.com', 'dmytro.kravchuk@example.com',
           'Volodymyr Savchenko', 200.00, 1750.00,
           'DRAFT LEASE AGREEMENT DLA-008 - SICHOVYKH COMMERCIAL', 'pending');

CREATE OR REPLACE VIEW agency.v_latest_quarter_analytics AS
WITH latest_quarter AS (
    SELECT date_trunc('quarter', MAX(entry_date))::date AS quarter_start
    FROM   agency.financial_entry
),
quarter_entries AS (
    SELECT lq.quarter_start,
           fc.name AS category_name,
           fe.entry_type,
           fe.amount,
           fe.signed_amount
    FROM   agency.financial_entry fe
    JOIN   agency.financial_category fc ON fc.id = fe.category_id
    CROSS JOIN latest_quarter lq
    WHERE  fe.entry_date >= lq.quarter_start
      AND  fe.entry_date <  lq.quarter_start + INTERVAL '3 months'
)
SELECT 'Q' || EXTRACT(QUARTER FROM qe.quarter_start)::int
           || ' ' || EXTRACT(YEAR FROM qe.quarter_start)::int       AS quarter,
       qe.category_name,
       qe.entry_type,
       COUNT(*)                                                      AS number_of_entries,
       SUM(qe.amount)                                                AS total_amount,
       ROUND(AVG(qe.amount), 2)                                      AS average_amount,
       SUM(qe.signed_amount)                                         AS net_effect_on_profit,
       ROUND(100 * SUM(qe.amount)
             / SUM(SUM(qe.amount)) OVER (PARTITION BY qe.entry_type), 2) AS share_of_type_pct
FROM   quarter_entries qe
GROUP  BY qe.quarter_start, qe.category_name, qe.entry_type
ORDER  BY qe.entry_type DESC, SUM(qe.amount) DESC;

SELECT * FROM agency.v_latest_quarter_analytics;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'manager_readonly') THEN
        CREATE ROLE manager_readonly
            LOGIN
            NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION
            CONNECTION LIMIT 5;
    END IF;
END
$$;

ALTER ROLE manager_readonly SET default_transaction_read_only = on;
ALTER ROLE manager_readonly SET statement_timeout = '30s';
ALTER ROLE manager_readonly IN DATABASE real_estate_agency_db SET search_path = agency;

REVOKE ALL ON DATABASE real_estate_agency_db FROM PUBLIC;
GRANT CONNECT ON DATABASE real_estate_agency_db TO manager_readonly;

GRANT USAGE ON SCHEMA agency TO manager_readonly;
GRANT SELECT ON ALL TABLES IN SCHEMA agency TO manager_readonly;
REVOKE INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER
    ON ALL TABLES IN SCHEMA agency FROM manager_readonly;

ALTER DEFAULT PRIVILEGES IN SCHEMA agency GRANT SELECT ON TABLES TO manager_readonly;

REVOKE EXECUTE ON FUNCTION agency.fn_update_property_column(INT, TEXT, TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION agency.fn_add_transaction(
    VARCHAR, VARCHAR, VARCHAR, VARCHAR, VARCHAR, NUMERIC, NUMERIC, VARCHAR, VARCHAR, DATE) FROM PUBLIC;
