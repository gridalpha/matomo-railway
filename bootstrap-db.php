<?php

/**
 * Creates Matomo's database and a least-privilege user for it, using the managed
 * database's superuser credentials. Idempotent, and re-run on every boot: a
 * template deploy cannot include a manual SQL step, and handing an analytics app
 * that installs plugins the whole instance's superuser is not an acceptable
 * substitute.
 */

function fail(string $message): never
{
    fwrite(STDERR, "railway: error: {$message}\n");
    exit(1);
}

function info(string $message): void
{
    fwrite(STDERR, "railway: {$message}\n");
}

function requireEnv(string $name): string
{
    $value = getenv($name);

    if ($value === false || $value === '') {
        fail("{$name} is required to bootstrap the database.");
    }

    return $value;
}

function requireIdentifier(string $name): string
{
    $value = requireEnv($name);

    if (!preg_match('/^[A-Za-z0-9_]+$/', $value)) {
        fail("{$name} must contain only letters, digits and underscores.");
    }

    return $value;
}

$adminUrl = requireEnv('MATOMO_DATABASE_ADMIN_URL');
$database = requireIdentifier('MATOMO_DATABASE_DBNAME');
$user = requireIdentifier('MATOMO_DATABASE_USERNAME');
$password = requireEnv('MATOMO_DATABASE_PASSWORD');

$parts = parse_url($adminUrl);

if ($parts === false || !isset($parts['host'], $parts['user'])) {
    fail('MATOMO_DATABASE_ADMIN_URL is not a valid connection URL.');
}

$dsn = sprintf('mysql:host=%s;port=%d', $parts['host'], $parts['port'] ?? 3306);

$pdo = null;

// Railway has no service ordering, so the database may still be starting.
for ($attempt = 1; $attempt <= 20; $attempt++) {
    try {
        $pdo = new PDO(
            $dsn,
            rawurldecode($parts['user']),
            rawurldecode($parts['pass'] ?? ''),
            [PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION]
        );

        break;
    } catch (PDOException $e) {
        info("waiting for the database (attempt {$attempt}/20): {$e->getMessage()}");
        sleep(3);
    }
}

if (!$pdo instanceof PDO) {
    fail('could not connect to the database with the administrative credentials.');
}

$account = sprintf('%s@%s', $pdo->quote($user), $pdo->quote('%'));
$quotedPassword = $pdo->quote($password);

// utf8mb4_general_ci is what Matomo's own installer picks for its tables.
$pdo->exec("CREATE DATABASE IF NOT EXISTS `{$database}` " .
    'CHARACTER SET utf8mb4 COLLATE utf8mb4_general_ci');

$pdo->exec("CREATE USER IF NOT EXISTS {$account} IDENTIFIED BY {$quotedPassword}");

// Keeps the account usable after the operator rotates the password variable.
$pdo->exec("ALTER USER {$account} IDENTIFIED BY {$quotedPassword}");

// CREATE TEMPORARY TABLES and LOCK TABLES are what archiving and the "optimize
// tables" task need; everything else is Matomo's schema management.
$pdo->exec('GRANT SELECT, INSERT, UPDATE, DELETE, CREATE, DROP, ALTER, INDEX, ' .
    "REFERENCES, CREATE TEMPORARY TABLES, LOCK TABLES ON `{$database}`.* TO {$account}");

$grants = $pdo->query("SHOW GRANTS FOR {$account}")->fetchAll(PDO::FETCH_COLUMN);

info("database `{$database}` and user `{$user}` are ready");

foreach ($grants as $grant) {
    info("grant: {$grant}");
}
