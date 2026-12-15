\getenv password DB_PASSWORD
CREATE ROLE curbwatch LOGIN PASSWORD :'password';
GRANT CONNECT ON DATABASE curbwatch TO curbwatch;
GRANT USAGE, CREATE ON SCHEMA public TO curbwatch;
