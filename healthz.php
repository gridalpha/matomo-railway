<?php

/**
 * Railway health check. Served at /healthz from outside the document root, so
 * Matomo's file-integrity check never sees it. It answers 200 only while the
 * database Matomo is configured against is actually reachable — a container
 * that is up but cannot reach MySQL is not serving analytics.
 */

header('Content-Type: text/plain; charset=utf-8');

$host = (string) getenv('MATOMO_DATABASE_HOST');

if ($host === '') {
    // No database configured yet: Apache answering at all is the whole check.
    echo "ok\n";
    exit;
}

$port = 3306;

if (str_contains($host, ':')) {
    [$host, $portPart] = explode(':', $host, 2);
    $port = (int) $portPart ?: 3306;
}

try {
    $pdo = new PDO(
        sprintf('mysql:host=%s;port=%d', $host, $port),
        (string) getenv('MATOMO_DATABASE_USERNAME'),
        (string) getenv('MATOMO_DATABASE_PASSWORD'),
        [PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION, PDO::ATTR_TIMEOUT => 5]
    );

    $pdo->query('SELECT 1');
} catch (Throwable $e) {
    // Never echoed: the driver puts the connection string in its message.
    error_log('healthz: database unreachable: ' . $e->getMessage());
    http_response_code(503);
    echo "database unreachable\n";
    exit;
}

echo "ok\n";
