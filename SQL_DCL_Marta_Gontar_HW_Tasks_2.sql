
-- 1. User with CONNECT only
REVOKE ALL ON DATABASE dvdrental FROM PUBLIC;
CREATE USER rentaluser WITH PASSWORD 'rentalpassword';
GRANT CONNECT ON DATABASE dvdrental TO rentaluser;


SET ROLE rentaluser;
SELECT * FROM customer;   
--SQL Error [42501]
RESET ROLE;

-- 2. Read customer
GRANT SELECT ON customer TO rentaluser;
SET ROLE rentaluser;
SELECT * FROM customer;
--Access to the table view
SELECT * FROM staff;   
-- SQL Error [42501]
RESET ROLE;

-- 3. Group
CREATE ROLE rental;
GRANT rental TO rentaluser;

-- 4. INSERT and UPDATE on rental
GRANT INSERT, UPDATE ON rental TO rental;

SET ROLE rentaluser;
INSERT INTO rental (rental_date, inventory_id, customer_id, staff_id)
VALUES ('2026-11-30 10:00:00+00', 1, 1, 1);
-- SQL Error [42501]
RESET ROLE;

GRANT USAGE ON SEQUENCE rental_rental_id_seq TO rental;
 
SET ROLE rentaluser;
INSERT INTO rental (rental_date, inventory_id, customer_id, staff_id)
VALUES ('2026-11-30 10:00:00+00', 1, 1, 1);          
--Updated Rows 1
UPDATE rental SET return_date = '2026-12-01 10:00:00+00' WHERE rental_id = 1;  
-- SQL Error [42501]
RESET ROLE;

GRANT SELECT ON rental TO rental;

SET ROLE rentaluser;
UPDATE rental SET return_date = '2026-12-01 10:00:00+00'
WHERE rental_id = 1;                                
--Updated Rows 1
RESET ROLE;


-- 5. Revoke INSERT
REVOKE INSERT ON rental FROM rental;

SET ROLE rentaluser;
INSERT INTO rental (rental_date, inventory_id, customer_id, staff_id)
VALUES ('2026-11-30 11:00:00+00', 2, 1, 1);          
-- SQL Error [42501]
RESET ROLE;

-- 6. Personal role
SELECT c.customer_id, c.first_name, c.last_name,
       (SELECT count(*) FROM rental  r WHERE r.customer_id = c.customer_id) AS rentals,
       (SELECT count(*) FROM payment p WHERE p.customer_id = c.customer_id) AS payments
FROM customer c WHERE c.customer_id = 1;

CREATE ROLE client_mary_smith LOGIN PASSWORD 'client_mary_smith_pwd';
GRANT CONNECT ON DATABASE dvdrental TO client_mary_smith;


