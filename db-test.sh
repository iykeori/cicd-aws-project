#!/bin/bash
# =============================================================================
# db-test.sh: asks the REAL app container "can you log in to the database?"
#
# It starts ONE extra copy of the running task definition (same image, same
# private subnets, same security group) but, instead of starting Apache, it
# runs a tiny PHP check that reads the DB_ settings from the image's .env and
# tries to connect. The answer goes to CloudWatch Logs and is printed here.
# The password is never printed, only its length.
# =============================================================================
set -euo pipefail
export AWS_PROFILE=iykeori AWS_REGION=us-east-1 AWS_PAGER=""
CLUSTER=nest-dev-cluster
SERVICE=nest-dev-service
CONTAINER=nest-dev-container
LOG_GROUP=/ecs/nest-dev-td

# The PHP check (same connection settings Laravel uses by default: no extra SSL options)
read -r -d '' PHP <<'PHPCODE' || true
$e = [];
foreach (file('/var/www/html/.env') as $l) {
  if (preg_match('/^(DB_[A-Z]+)=(.*)$/', trim($l), $m)) { $e[$m[1]] = trim($m[2], chr(34) . chr(39)); }
}
echo 'host=' . $e['DB_HOST'] . ' db=' . $e['DB_DATABASE'] . ' user=' . $e['DB_USERNAME'] . ' pwlen=' . strlen($e['DB_PASSWORD']) . PHP_EOL;
echo 'php=' . PHP_VERSION . PHP_EOL;
try {
  $p = new PDO('mysql:host=' . $e['DB_HOST'] . ';port=3306;dbname=' . $e['DB_DATABASE'], $e['DB_USERNAME'], $e['DB_PASSWORD'], [PDO::ATTR_TIMEOUT => 5]);
  echo 'DB OK, tables=' . $p->query('SHOW TABLES')->rowCount() . PHP_EOL;
  $ssl = $p->query("SHOW STATUS LIKE 'Ssl_cipher'")->fetch();
  echo 'tls=' . ($ssl[1] ?: 'none') . PHP_EOL;
} catch (Throwable $x) {
  echo 'DB FAIL: ' . $x->getMessage() . PHP_EOL;
}
// Second try WITH encryption (TLS on, certificate not checked) to prove whether TLS is the blocker
try {
  $p = new PDO('mysql:host=' . $e['DB_HOST'] . ';port=3306;dbname=' . $e['DB_DATABASE'], $e['DB_USERNAME'], $e['DB_PASSWORD'],
    [PDO::ATTR_TIMEOUT => 5, PDO::MYSQL_ATTR_SSL_CA => '/etc/pki/tls/certs/ca-bundle.crt', PDO::MYSQL_ATTR_SSL_VERIFY_SERVER_CERT => false]);
  echo 'WITH TLS: DB OK, tables=' . $p->query('SHOW TABLES')->rowCount() . PHP_EOL;
} catch (Throwable $x) {
  echo 'WITH TLS: DB FAIL: ' . $x->getMessage() . PHP_EOL;
}
// Can the app's own config turn TLS on from .env?
$cfg = @file_get_contents('/var/www/html/config/database.php');
echo 'config/database.php mentions MYSQL_ATTR_SSL_CA: ' . (strpos((string)$cfg, 'MYSQL_ATTR_SSL_CA') !== false ? 'yes' : 'no') . PHP_EOL;
PHPCODE

TD=$(aws ecs describe-services --cluster $CLUSTER --services $SERVICE --query "services[0].taskDefinition" --output text)
NET=$(aws ecs describe-services --cluster $CLUSTER --services $SERVICE --query "services[0].networkConfiguration" --output json)
OVR=$(jq -n --arg c "$PHP" --arg n "$CONTAINER" '{containerOverrides:[{name:$n,command:["php","-r",$c]}]}')

TASK=$(aws ecs run-task --cluster $CLUSTER --task-definition "$TD" --launch-type FARGATE \
  --network-configuration "$NET" --overrides "$OVR" --query "tasks[0].taskArn" --output text)
echo "Started test task on ${TD##*/}, waiting for it to finish (about 1-2 minutes)..."
aws ecs wait tasks-stopped --cluster $CLUSTER --tasks "$TASK"
sleep 5   # give CloudWatch a moment

echo "===== result from inside the container ====="
aws logs get-log-events --log-group-name $LOG_GROUP \
  --log-stream-name "ecs/$CONTAINER/${TASK##*/}" --query "events[].message" --output text | tr '\t' '\n'

echo "===== for comparison: dev-secrets password length ====="
aws secretsmanager get-secret-value --secret-id dev-secrets --query SecretString --output text \
  | jq -r .password | tr -d '\n' | wc -c
