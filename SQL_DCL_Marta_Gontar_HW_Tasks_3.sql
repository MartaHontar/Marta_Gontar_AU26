


GRANT USAGE   ON SCHEMA public      TO client_mary_smith;

-- 2. Table privileges (RLS only filters rows, GRANTs still decide access)
GRANT SELECT ON rental, payment TO client_mary_smith;

-- Only the columns the policies need to identify the customer
GRANT SELECT (customer_id, first_name, last_name) ON customer TO client_mary_smith;

-- 3. Enable row-level security
ALTER TABLE customer ENABLE ROW LEVEL SECURITY;
ALTER TABLE rental   ENABLE ROW LEVEL SECURITY;
ALTER TABLE payment  ENABLE ROW LEVEL SECURITY;

-- 4. Policies
-- 4a. customer: the client can see only the row that matches their role name
CREATE POLICY client_customer_select ON customer
    FOR SELECT TO client_mary_smith
    USING ('client_' || lower(first_name) || '_' || lower(last_name) = current_user);

-- 4b. rental
CREATE POLICY client_rental_select ON rental
    FOR SELECT TO client_mary_smith
    USING (customer_id = (
        SELECT c.customer_id
        FROM   customer c
        WHERE  'client_' || lower(c.first_name) || '_' || lower(c.last_name) = current_user
    ));

-- 4c. payment
CREATE POLICY client_payment_select ON payment
    FOR SELECT TO client_mary_smith
    USING (customer_id = (
        SELECT c.customer_id
        FROM   customer c
        WHERE  'client_' || lower(c.first_name) || '_' || lower(c.last_name) = current_user
    ));

-- 5. Check
SELECT tablename, policyname, roles, cmd
FROM   pg_policies
WHERE  tablename IN ('customer', 'rental', 'payment')
ORDER  BY tablename;

-- Reference numbers for Mary Smith
SELECT c.customer_id, c.first_name, c.last_name,
       (SELECT count(*) FROM rental  r WHERE r.customer_id = c.customer_id) AS rentals,
       (SELECT count(*) FROM payment p WHERE p.customer_id = c.customer_id) AS payments
FROM   customer c
WHERE  c.first_name = 'MARY' AND c.last_name = 'SMITH';

SET ROLE client_mary_smith;

--Check
SELECT customer_id, first_name, last_name FROM customer;            


SELECT count(*) AS my_rentals, min(customer_id) AS min_cust, max(customer_id) AS max_cust
FROM   rental;                                                      

SELECT count(*) AS my_payments, min(customer_id) AS min_cust, max(customer_id) AS max_cust
FROM   payment;                                                     

SELECT rental_id, rental_date, inventory_id, return_date
FROM   rental  ORDER BY rental_date LIMIT 5;

SELECT payment_id, amount, payment_date
FROM   payment ORDER BY payment_date LIMIT 5;
--All the function pass, but only return 1 value

SELECT * FROM rental  WHERE customer_id <> 1;                      
SELECT * FROM payment WHERE customer_id <> 1;                       
SELECT * FROM rental  WHERE customer_id = 2;                        
SELECT * FROM payment WHERE customer_id = 2;                        
SELECT customer_id, first_name FROM customer WHERE customer_id = 2; 
--does not show any rows

SELECT * FROM customer;                                             
SELECT * FROM staff;                                               
INSERT INTO rental (rental_date, inventory_id, customer_id, staff_id)
VALUES (now(), 1, 2, 1);                                           
UPDATE payment SET amount = 0;                                     
--error
RESET ROLE;



-- One login account for the web application
CREATE ROLE app_proxy LOGIN PASSWORD 'app_proxy_pwd' NOINHERIT;

-- Allowed to switch into the customer role
GRANT client_mary_smith TO app_proxy;

-- The app logs in as app_proxy; after Mary authenticates in the web UI:
SET ROLE client_mary_smith;

SELECT count(*) FROM rental;    --only Mary's rows
SELECT * FROM staff;            -- ERROR 42501

RESET ROLE;                     -- back to app_proxy
