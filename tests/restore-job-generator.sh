#!/usr/bin/env bash
# End-to-end test of downloads/usp_GenerateRestoreJobs.sql against a real SQL Server
# running in a container named "sql". The same instance is both source and target.
set -u
FAILS=0
SQLCMD=$(docker exec sql bash -c 'ls /opt/mssql-tools18/bin/sqlcmd /opt/mssql-tools/bin/sqlcmd 2>/dev/null | head -1')
[ -n "$SQLCMD" ] || { echo "::error::sqlcmd not found in the container"; exit 1; }

q() { docker exec -i sql "$SQLCMD" -S localhost -U sa -P "$SA_PW" -C -b -I "$@"; }

annotate() { # title, file
  local body; body=$(tail -c 3500 "$2" | sed -e 's/%/%25/g' | sed -e ':a;N;$!ba;s/\r//g;s/\n/%0A/g')
  echo "::error title=$1::$body"
}
fail() { FAILS=$((FAILS+1)); echo "FAIL: $1"; [ -n "${2:-}" ] && annotate "$1" "$2"; }
pass() { echo "PASS: $1"; }

echo "Waiting for SQL Server..."
for i in $(seq 1 60); do q -Q "SELECT 1" >/dev/null 2>&1 && break; sleep 2; done
q -h -1 -W -Q "SET NOCOUNT ON; SELECT @@VERSION" | head -2
docker exec sql mkdir -p /var/opt/mssql/backup

# ---------------------------------------------------------------- 1. install
docker cp downloads/usp_GenerateRestoreJobs.sql sql:/tmp/usp_GenerateRestoreJobs.sql
if q -d master -i /tmp/usp_GenerateRestoreJobs.sql > /tmp/install.out 2>&1; then pass "procedure installs"
else cat /tmp/install.out; fail "procedure installs" /tmp/install.out; exit 1; fi

# ---------------------------------------------------------------- helpers
scalar() { q -d master -h -1 -W -Q "SET NOCOUNT ON; $1" 2>&1 | tr -d '\r' | grep -v '^$' | tail -1; }

make_db() { # name: FULL recovery, one row, full backup, row, diff, row, log, (marker time), row, log
  cat > /tmp/mk.sql <<SQL
SET NOCOUNT ON;
IF DB_ID(N'$1') IS NOT NULL BEGIN ALTER DATABASE [$1] SET SINGLE_USER WITH ROLLBACK IMMEDIATE; DROP DATABASE [$1]; END;
CREATE DATABASE [$1];
ALTER DATABASE [$1] SET RECOVERY FULL;
GO
CREATE TABLE [$1].dbo.t (id int IDENTITY PRIMARY KEY, note varchar(20) NOT NULL);
INSERT [$1].dbo.t (note) VALUES ('before full');
BACKUP DATABASE [$1] TO DISK = N'/var/opt/mssql/backup/$1_full.bak' WITH INIT;
INSERT [$1].dbo.t (note) VALUES ('before diff');
BACKUP DATABASE [$1] TO DISK = N'/var/opt/mssql/backup/$1_diff.bak' WITH DIFFERENTIAL, INIT;
INSERT [$1].dbo.t (note) VALUES ('before log1');
BACKUP LOG [$1] TO DISK = N'/var/opt/mssql/backup/$1_log1.trn' WITH INIT;
SQL
  docker cp /tmp/mk.sql sql:/tmp/mk.sql
  q -d master -i /tmp/mk.sql > /tmp/mk.out 2>&1 || { cat /tmp/mk.out; fail "create $1" /tmp/mk.out; return 1; }
}

more_logs() { # name, suffix: one more row and one more log backup
  q -d master -Q "SET NOCOUNT ON; INSERT [$1].dbo.t (note) VALUES ('before log$2'); BACKUP LOG [$1] TO DISK = N'/var/opt/mssql/backup/$1_log$2.trn' WITH INIT;" > /tmp/ml.out 2>&1 \
    || { cat /tmp/ml.out; fail "log backup $2 of $1" /tmp/ml.out; }
}

gen() { # label, EXEC arguments. Runs the procedure, extracts the job script, creates the job.
  local label=$1; shift
  if ! q -d master -y 0 -Q "SET NOCOUNT ON; EXEC dbo.usp_GenerateRestoreJobs $*" > "/tmp/$label.out" 2>&1; then
    cat "/tmp/$label.out"; fail "$label: procedure runs" "/tmp/$label.out"; return 1; fi
  pass "$label: procedure runs"
  python3 - "/tmp/$label.out" "/tmp/$label.job.sql" <<'PY'
import re, sys
t = open(sys.argv[1], encoding='utf-8', errors='replace').read()
m = re.search(r'<\?JobScript (.*?)\?>', t, re.S)
open(sys.argv[2], 'w', encoding='utf-8').write(m.group(1) if m else '')
sys.exit(0 if m else 3)
PY
  [ $? -eq 0 ] || { tail -30 "/tmp/$label.out"; fail "$label: job script returned" "/tmp/$label.out"; return 1; }
  docker cp "/tmp/$label.job.sql" "sql:/tmp/$label.job.sql"
  if q -d master -i "/tmp/$label.job.sql" > "/tmp/$label.create.out" 2>&1; then pass "$label: job script creates the job"
  else cat "/tmp/$label.create.out"; fail "$label: job script creates the job" "/tmp/$label.create.out"; return 1; fi
}

run_job() { # job name. Starts it, waits for the outcome, fails unless it succeeded.
  cat > /tmp/run.sql <<SQL
SET NOCOUNT ON;
DECLARE @job sysname = N'$1', @id uniqueidentifier, @i int = 0, @st int;
SELECT @id = job_id FROM msdb.dbo.sysjobs WHERE name = @job;
IF @id IS NULL BEGIN RAISERROR('Job not found', 16, 1); RETURN; END;
EXEC msdb.dbo.sp_start_job @job_name = @job;
WHILE @i < 150
BEGIN
    WAITFOR DELAY '00:00:02';
    SELECT TOP (1) @st = run_status FROM msdb.dbo.sysjobhistory WHERE job_id = @id AND step_id = 0 ORDER BY instance_id DESC;
    IF @st IS NOT NULL BREAK;
    SET @i += 1;
END;
SELECT h.step_id, h.step_name, h.run_status, LEFT(h.message, 1500) AS message
FROM msdb.dbo.sysjobhistory AS h WHERE h.job_id = @id ORDER BY h.instance_id;
IF ISNULL(@st, -1) <> 1 RAISERROR('Job did not succeed (run_status %d)', 16, 1, @st);
SQL
  docker cp /tmp/run.sql sql:/tmp/run.sql
  if q -d master -y 1600 -i /tmp/run.sql > "/tmp/run_$1.out" 2>&1; then pass "job $1 succeeds"
  else cat "/tmp/run_$1.out"; fail "job $1 succeeds" "/tmp/run_$1.out"; return 1; fi
}

expect() { # label, query, expected value
  local got; got=$(scalar "$2")
  if [ "$got" = "$3" ]; then pass "$1 (= $3)"; else echo "$got" > /tmp/exp.out; fail "$1: expected $3, got $got" /tmp/exp.out; fi
}

# ---------------------------------------------------------------- A. full backup only (default)
make_db A1 && make_db A2 && {
  gen A "@JobName = N'T_A', @DatabaseList = N'A1 A2', @WithReplace = 1" && run_job T_A && {
    expect "A1 restored to the full backup" "SELECT COUNT(*) FROM A1.dbo.t" 1
    expect "A2 restored to the full backup" "SELECT COUNT(*) FROM A2.dbo.t" 1
    expect "A1 online" "SELECT state_desc FROM sys.databases WHERE name = N'A1'" ONLINE
  }
}

# ---------------------------------------------------------------- B. LATEST: full + differential + logs
make_db B1 && { more_logs B1 2
  gen B "@JobName = N'T_B', @DatabaseList = N'B1', @RestoreTo = 'LATEST', @WithReplace = 1, @RunCheckDB = 1" && run_job T_B &&
    expect "B1 restored to the last log" "SELECT COUNT(*) FROM B1.dbo.t" 4
}

# ---------------------------------------------------------------- C. point in time
make_db C1 && {
  sleep 2; STOP=$(scalar "SELECT CONVERT(varchar(19), GETDATE(), 120)"); sleep 2
  more_logs C1 2
  gen C "@JobName = N'T_C', @DatabaseList = N'C1', @RestoreTo = '$STOP', @WithReplace = 1" && run_job T_C &&
    expect "C1 restored to $STOP" "SELECT COUNT(*) FROM C1.dbo.t" 3
}

# ---------------------------------------------------------------- D. NORECOVERY, then a follow-up log job
make_db D1 && {
  gen D "@JobName = N'T_D', @DatabaseList = N'D1', @RestoreTo = 'LATEST', @Recovery = 'NORECOVERY', @WithReplace = 1" && {
    more_logs D1 2; more_logs D1 3
    gen D2 "@JobName = N'T_D2', @DatabaseList = N'D1', @ApplyLogsOnly = 1" &&
    run_job T_D && expect "D1 left restoring" "SELECT state_desc FROM sys.databases WHERE name = N'D1'" RESTORING &&
    run_job T_D2 && expect "D1 has the later logs" "SELECT COUNT(*) FROM D1.dbo.t" 5
  }
}

# ---------------------------------------------------------------- E. STANDBY
make_db E1 && {
  gen E "@JobName = N'T_E', @DatabaseList = N'E1', @RestoreTo = 'LATEST', @Recovery = 'STANDBY', @StandbyFolder = N'/var/opt/mssql/backup', @WithReplace = 1" && run_job T_E && {
    expect "E1 in standby" "SELECT CONVERT(int, is_in_standby) FROM sys.databases WHERE name = N'E1'" 1
    expect "E1 readable in standby" "SELECT COUNT(*) FROM E1.dbo.t" 3
  }
}

# ---------------------------------------------------------------- F. a database with no backup is skipped, the rest still work
make_db F1 && q -d master -Q "IF DB_ID(N'F_none') IS NULL CREATE DATABASE F_none;" >/dev/null 2>&1
gen F "@JobName = N'T_F', @DatabaseList = N'F1, F_none', @WithReplace = 1" && {
  grep -q "SKIPPED" /tmp/F.out && pass "F_none reported as skipped" || fail "F_none reported as skipped" /tmp/F.out
  run_job T_F && expect "F1 restored" "SELECT COUNT(*) FROM F1.dbo.t" 1
}

echo
if [ "$FAILS" -eq 0 ]; then echo "All tests passed."; else echo "$FAILS test(s) failed."; exit 1; fi
