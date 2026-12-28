---
layout: post
title: "TLS certificates for SQL Server and PostgreSQL: request, install, verify and rotate"
seo_title: "TLS certificates for SQL Server and PostgreSQL"
description: "How to request a TLS certificate that SQL Server and PostgreSQL will accept, install it, prove clients check it, and replace it before it expires."
level: Intermediate
versions: "SQL Server 2019 (15.x) and later on Windows; PostgreSQL 16 to 18 on Linux"
tags: [tls, certificates, sql-server, postgresql, encryption, network, security, certificate-rotation]
quick:
  points:
    - 'Put every name clients use in the Subject Alternative Name: server, short name, alias and listener.'
    - 'SQL Server needs KeySpec AT_KEYEXCHANGE, the Server Authentication usage, and read access to the private key for the service account.'
    - 'PostgreSQL picks up a new certificate on a reload. Plan a restart window for SQL Server.'
  command: |
    openssl s_client -starttls postgres -connect pgprod01.corp.example:5432 \
      </dev/null 2>/dev/null | openssl x509 -noout -subject -enddate
  lang: bash
  then:
    - 'That shows the certificate PostgreSQL is really serving. If the date is the old one after a reload, read the server log.'
    - 'An expired certificate does not stop SQL Server. It stops the clients that validate, so alert on the date.'
  links:
    - text: 'Rotate without surprises'
      to: '#rotate-before-it-expires'
    - text: 'Prove the client checks it'
      to: '#prove-the-client-checks-it'
---

A database certificate does two jobs: it encrypts the connection, and it proves the client reached the right server. The second job only works if the certificate carries the name the client typed, comes from an authority the client trusts, and has not expired. Get those three right, set clients to check them, and put the expiry date in your monitoring.

The examples use `sqlprod01.corp.example` and `pgprod01.corp.example`. If a connection is failing right now, start with [Fixing "cannot connect to SQL Server"]({{ '/tutorials/2026/12/08/fixing-cannot-connect-to-sql-server-step-by-step/' | relative_url }}).

## 1. List the names and pick the authority

Write down every name in every connection string: the full name, the short name, DNS aliases, the availability group listener, the failover cluster's virtual name. They all go in the Subject Alternative Name (SAN).

For servers inside your network, an internal certificate authority (CA) is the usual choice, because domain machines can be set to trust it. With a public CA, expect to renew often: the CA/Browser Forum voted to cut the maximum life of publicly trusted TLS certificates from 398 days to 47, in stages from March 2026 to March 2029. Those rules cover certificates for servers "accessible through the Internet", not your internal CA.

Source: [Ballot SC-081v3](https://cabforum.org/2025/04/11/ballot-sc081v3-introduce-schedule-of-reducing-validity-and-data-reuse-periods/).

## 2. Request the SQL Server certificate

SQL Server is strict about what it accepts:

- Stored in the local computer store, or the service account's store.
- Enhanced Key Usage includes Server Authentication (`1.3.6.1.5.5.7.3.1`).
- `KeySpec` is `AT_KEYEXCHANGE`, which means an older-style provider. Certificates made with a Key Storage Provider have `KeySpec = 0` and do not work.

With Active Directory Certificate Services, use `certlm.msc`: **Personal > Certificates > All Tasks > Request New Certificate**, and ask the CA team for a template that meets the list above. For any other CA, save this as `sqlprod01.inf`:

```ini
[NewRequest]
Subject = "CN=sqlprod01.corp.example"
KeyLength = 2048
KeySpec = AT_KEYEXCHANGE
KeyUsage = 0xa0
HashAlgorithm = sha256
MachineKeySet = true
Exportable = false
ProviderName = "Microsoft RSA SChannel Cryptographic Provider"
ProviderType = 12
RequestType = PKCS10

[Extensions]
2.5.29.37 = "{text}"
_continue_ = "1.3.6.1.5.5.7.3.1"
2.5.29.17 = "{text}"
_continue_ = "DNS=sqlprod01.corp.example&"
_continue_ = "DNS=sqlprod01&"
_continue_ = "DNS=saleslistener.corp.example&"
```

Create the request from an elevated prompt on the server, send the `.req` file to the CA, then accept the file that comes back:

```powershell
certreq -new sqlprod01.inf sqlprod01.req
certreq -accept sqlprod01.cer
```

Check the result in Windows PowerShell. `KeySpec` must say `Exchange`:

```powershell
Get-ChildItem Cert:\LocalMachine\My | ForEach-Object {
    $key = $_.PrivateKey
    [PSCustomObject]@{
        Subject    = $_.Subject
        Thumbprint = $_.Thumbprint
        KeySpec    = if ($key) { $key.CspKeyContainerInfo.KeyNumber } else { 'No private key' }
        NotAfter   = $_.NotAfter
    }
} | Format-Table -AutoSize
```

For a failover cluster instance, the certificate carries the virtual server name and goes on every node. So request it with an exportable key (`Exportable = true`). For an availability group, use one certificate naming all replicas and listeners, or one per replica that includes the listener names.

Sources: [Certificate requirements](https://learn.microsoft.com/en-us/sql/database-engine/configure-windows/certificate-requirements?view=sql-server-ver17), [certreq](https://learn.microsoft.com/en-us/windows-server/administration/windows-commands/certreq_1).

## 3. Install it in SQL Server

1. In `certlm.msc`, right-click the certificate, choose **All Tasks > Manage Private Keys**, and give the SQL Server service account **Read**.
2. In SQL Server Configuration Manager, expand **SQL Server Network Configuration**, right-click **Protocols for** your instance and choose **Properties**.
3. On the **Certificate** tab, select the certificate, then **Apply**.
4. Restart the instance in a maintenance window.

> Do not skip the private key step. Microsoft warns that without read access the SQL Server service can fail to restart.

Then check what was loaded:

```sql
EXEC sp_readerrorlog 0, 1, N'loaded for encryption';
```

You want the line with a `Cert Hash(sha1)` that matches your thumbprint. "A self-generated certificate was successfully loaded for encryption" means SQL Server did not use yours.

Leave **Force Encryption** (Flags tab) at No until step 5 shows that every client is ready. Changing it needs a restart too.

Sources: [Encrypt connections by importing a certificate](https://learn.microsoft.com/en-us/sql/database-engine/configure-windows/configure-sql-server-encryption?view=sql-server-ver17), [Certificate management](https://learn.microsoft.com/en-us/sql/database-engine/configure-windows/manage-certificates?view=sql-server-ver17), [messages 26000 to 27999](https://learn.microsoft.com/en-us/sql/relational-databases/errors-events/database-engine-events-and-errors-26000-to-27999?view=sql-server-ver16).

## 4. Request and install it in PostgreSQL

Create the key and request on the server, then send the `.csr` to the CA:

```bash
umask 077
openssl req -new -newkey rsa:2048 -nodes \
  -subj "/CN=pgprod01.corp.example" \
  -addext "subjectAltName=DNS:pgprod01.corp.example,DNS:pgprod01" \
  -keyout pgprod01.key -out pgprod01.csr
openssl req -in pgprod01.csr -noout -text | grep -A1 "Alternative Name"
```

Check the SAN again on the certificate you get back, because the CA decides what goes in it. Put the server certificate first in the `.crt` file, then any intermediate certificates. The root is not needed. Install both files outside the data directory:

```bash
sudo install -d -o postgres -g postgres -m 700 /etc/postgresql-tls
sudo install -o postgres -g postgres -m 600 pgprod01.key /etc/postgresql-tls/server.key
sudo install -o postgres -g postgres -m 644 pgprod01.crt /etc/postgresql-tls/server.crt
```

PostgreSQL rejects a key file that other users can read. Now turn TLS on. A reload is enough:

```sql
ALTER SYSTEM SET ssl_cert_file = '/etc/postgresql-tls/server.crt';
ALTER SYSTEM SET ssl_key_file = '/etc/postgresql-tls/server.key';
ALTER SYSTEM SET ssl = on;
SELECT pg_reload_conf();
```

This allows TLS but does not require it. To require it, use `hostssl` lines in `pg_hba.conf`, and remove or change any `host` line that would still match, because `host` accepts unencrypted connections too:

```text
hostssl  all  all  192.0.2.0/24  scram-sha-256
```

Sources: [Secure TCP/IP connections with SSL](https://www.postgresql.org/docs/18/ssl-tcp.html), [pg_hba.conf](https://www.postgresql.org/docs/current/auth-pg-hba-conf.html).

## 5. Prove the client checks it

Encryption alone does not prove identity. These client settings do:

| Client | Setting | What it checks |
| --- | --- | --- |
| SQL Server (Microsoft.Data.SqlClient) | `Encrypt=Mandatory;TrustServerCertificate=false` | Trust chain, dates and server name |
| SQL Server 2022 and later | `Encrypt=Strict` | The same, and `TrustServerCertificate` cannot switch it off |
| PostgreSQL (libpq) | `sslmode=verify-full` | Trust chain and host name |

libpq's default, `sslmode=prefer`, checks nothing and can fall back to no encryption. Test with the CA's root file:

```bash
psql "host=pgprod01.corp.example dbname=salesdb user=app_user sslmode=verify-full sslrootcert=/etc/ssl/certs/corp-root.crt"
```

Then find who is still connecting without encryption. On SQL Server:

```sql
SELECT s.login_name, s.program_name, c.client_net_address, c.encrypt_option
FROM sys.dm_exec_connections AS c
JOIN sys.dm_exec_sessions AS s ON s.session_id = c.session_id
WHERE c.net_transport = 'TCP'
  AND c.encrypt_option = 'FALSE';
```

On PostgreSQL:

```sql
SELECT a.usename, a.application_name, a.client_addr
FROM pg_stat_activity AS a
JOIN pg_stat_ssl AS s ON s.pid = a.pid
WHERE a.client_addr IS NOT NULL
  AND NOT s.ssl;
```

Both show only current connections, so run them several times, including during batch jobs.

Sources: [SqlClient encryption and validation](https://learn.microsoft.com/en-us/sql/connect/ado-net/encryption-and-certificate-validation?view=sql-server-ver16), [TDS 8.0](https://learn.microsoft.com/en-us/sql/relational-databases/security/networking/tds-8?view=sql-server-ver17), [libpq SSL support](https://www.postgresql.org/docs/18/libpq-ssl.html).

## 6. Rotate before it expires

An expired certificate is easy to miss on SQL Server, which keeps running with it. Clients that validate start failing, while clients set to trust anything carry on.

**SQL Server.** Install the new certificate next to the old one, give the service account read access, select it in Configuration Manager and restart in a window. In an availability group, do the secondaries first, fail over, then do the old primary. Remove the old certificate only after the error log shows the new hash.

**PostgreSQL.** First check that the new key and certificate belong together. The two hashes must match:

```bash
openssl x509 -in pgprod01.crt -noout -pubkey | sha256sum
sudo openssl pkey -in pgprod01.key -pubout | sha256sum
```

Copy both files into place with the `install` commands from step 4, run `SELECT pg_reload_conf();`, then ask the server what it is serving:

```bash
openssl s_client -starttls postgres -connect pgprod01.corp.example:5432 \
  </dev/null 2>/dev/null | openssl x509 -noout -subject -enddate
```

Do not trust the `t` that `pg_reload_conf()` returns. In a test on PostgreSQL 16, a certificate with the wrong key still returned `t`; the server kept serving the old certificate and wrote "SSL configuration was not reloaded" to its log. Fix it at once, because the same mismatch at the next restart stops the server from starting. With the right key in place, new connections got the new certificate and a session that was already open kept working.

If the new certificate comes from a **different CA**, add the new root to every client before you change the server.

## Checklist

| Check | SQL Server | PostgreSQL |
| --- | --- | --- |
| All client names in the SAN | Yes | Yes |
| Key readable by the service account only | Manage Private Keys | `600`, owner `postgres` |
| Takes effect on | Restart | Reload |
| Proof it loaded | Cert Hash in the error log | `openssl s_client` |
| Clients validate | `TrustServerCertificate=false` or `Encrypt=Strict` | `sslmode=verify-full` |
| Expiry date monitored | Yes | Yes |

For the other encryption layers, see [Database encryption explained]({{ '/tutorials/2026/12/07/database-encryption-explained/' | relative_url }}). For a wider certificate inventory, see [Post-quantum readiness for DBAs]({{ '/tutorials/2026/12/08/post-quantum-readiness-for-dbas/' | relative_url }}).

## References

- [Certificate requirements for SQL Server](https://learn.microsoft.com/en-us/sql/database-engine/configure-windows/certificate-requirements?view=sql-server-ver17)
- [Connect with strict encryption](https://learn.microsoft.com/en-us/sql/relational-databases/security/networking/connect-with-strict-encryption?view=sql-server-ver17)
- [sys.dm_exec_connections](https://learn.microsoft.com/en-us/sql/relational-databases/system-dynamic-management-objects/sys-dm-exec-connections-transact-sql?view=sql-server-ver16)
- [sp_readerrorlog](https://learn.microsoft.com/en-us/sql/relational-databases/system-stored-procedures/sp-readerrorlog-transact-sql?view=sql-server-ver17)
- [PostgreSQL: Secure TCP/IP connections with SSL](https://www.postgresql.org/docs/18/ssl-tcp.html)
- [PostgreSQL: pg_settings](https://www.postgresql.org/docs/18/view-pg-settings.html)
- [PostgreSQL: monitoring statistics (pg_stat_ssl)](https://www.postgresql.org/docs/18/monitoring-stats.html)
