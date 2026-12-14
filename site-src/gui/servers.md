# Step 3: Servers and install

*Which servers?* Enter the servers, the accounts and the passwords, and have the servers checked. When the check
passes, the same page shows what will be installed and its button becomes **Install the lab**.

![The Servers step: the account for all servers, one line per server, the Vault passwords below](../assets/window/09-servers.png)

## The servers

The card **Servers** has one line per server the lab needs, in the order they are installed. The servers must be
freshly installed machines this computer can reach: Windows with WinRM over HTTPS, Linux with SSH
([Server prerequisites](../servers/prerequisites.md)).

### One account for all servers

In a lab with two or more Windows servers, the line **All Windows servers** on top takes their account (default
`Administrator`) and its password once. Two or more Linux servers get a line **All Linux servers** (default
`root`) the same way. Every server of that kind uses it; the account and password boxes on its own line are
empty and say *as above*. A server with another account or another password gets it on its own line: what is
typed there wins for that server.

A lab with one server of a kind has no such line: its account and password are on the line of the server.

### One line per server

| Column | What to enter |
|---|---|
| **Server for** | What the server becomes, for example *PVWA + CPM* or *PSMP + HTML5 Gateway*, and Windows or Linux. Components that share a server are one line. |
| **Computer name** | The name the server already has. PVWA is reached under this name later (`https://<name>/PasswordVault`). *not needed* for the Vault servers. The field starts with a default (`PVWA01`, `psmp01`, ...): replace it with the real name. |
| **Address** | The IP address (or DNS name) of the server. Every server needs its own. |
| **Account**, **Password** | Only when this server differs from the line for all servers (or the lab has one server of its kind): a local administrator on Windows, `root` on Linux. |
| **Check** | After the server check: *ready* or *problem*. |

With a new domain there is one more line, **Domain controller**: the server that becomes the domain controller.
Its administrator becomes the administrator of the new domain, with the same password, and that password is
also set as the restore mode password of the domain. With a domain you already have, the line **Existing domain
(a DNS server of it)** takes the address of one of its DNS servers and a domain account that may join
computers; that account is always entered on its own line.

## The Vault passwords

The card **Vault**:

- **New Vault:** *Vault Administrator password* and *Vault Master password*, the passwords to set for the Vault
  users Administrator and Master; with a DR Vault also *Vault DR user password*, for the user the DR Vault
  replicates with. Letters, digits and the usual signs, no space and no double quote.
- **Vault I already have:** *Address of the Vault you already have* and *Password of the Vault user
  Administrator* (the password it has now).

With PSMP, an HTML5 Gateway or PTA in the lab, tick **I have read and accept the CyberArk end user license
agreement of the Linux installers (PSMP, HTML5 Gateway, PTA)**.

Passwords are kept in memory only, never in a file.

## More options: who installs

Behind the line **More options: who installs** under the Vault card:

| Entry | What it is for |
|---|---|
| **User name**, **Company** | What the CyberArk installers record as who installed them. Empty: the CyberArk defaults. |
| **Time zone of the Vault server** | A tz database name, for example `Europe/Berlin`. PTA reads the times in the Vault audit with it. Empty: UTC. Only with PTA in the lab. |

The vendor hardening is chosen on the [Lab step](lab.md#hardening).

## Keep these entries

**Save the lab file...** at the top of the page (and in the navigation on the left) writes the lab, the servers,
their names and accounts to a JSON file, so that you need not type them again. No password is saved, and no
server is contacted. Open the file later with **Open a saved lab file** on the start page or with
`Start-PASeasyInstall -Config <file>`, or install it from the prompt with `Install-PASLab -Path <file>`.

## Check the servers

**Check the servers** at the top right changes nothing on any server. Missing or wrong entries are listed first,
and nothing is checked until they are corrected. Then the button says *Checking...*, the form is locked, and a
box says which part is running:

1. **Part 1 of 2**, a few seconds: does every server answer at its address?
2. **Part 2 of 2**, up to a minute per server: can the account sign in, and is the server ready (operating
   system, free disk space, no pending restart, and more)?

![The server check is running](../assets/window/10-servers-checking.png)

- When a server does not answer, part 2 is not run.
- *The servers are not ready* lists every problem with its server and the reason, and the line of that server
  says *problem*. Correct it and press **Check the servers** again.
- *The plan has problems* lists what the installer's own check of the lab found, for example a file a new Vault
  needs that is not in the media. Go **Back**, correct it and come here again.
- **Every check (...)** under the box unfolds one line per check and server, with its result.

A wrong root password of a Linux server is found here: the check signs in the way the installation will. It also
looks at what the server is: a server for PTA must be of the RHEL family with 8 GB of memory, and the check
says so when it is not.

## Ready to install

When every server passed, the page does not change to another one. Its title becomes **Ready to install**, and
on top it shows what the check found and what will be installed:

![The servers are ready: what will be installed, the summary of the lab, and Install the lab at the top right](../assets/window/12-ready.png)

- *The servers are ready. Nothing has been changed on them yet.*
- **What will be installed**: one line per component in the order of the plan: its number, what it is, on which
  server (address and name), and which installer file is used. The numbers are the order of the plan, not a
  waiting line: the servers are installed at the same time
  ([Servers at the same time](../concepts/parallel.md)).
- **This lab**: its name, the Vault, the number of servers, the domain, about how long the installation takes,
  and **Hardening**: *off: the servers keep their settings* or *on: the vendor hardening is applied*.
- **The same from PowerShell** unfolds the commands that build the same lab from the prompt.

The form with the servers stays below. Changing an entry there (an address, an account, a password) takes the
summary away again, and the button checks the servers once more before anything can be installed. The same
happens when you go to another step and come back.

The window always uses the Lab profile: it relaxes a few things compared with a production installation, for
example self-signed certificates. They are fine for a lab and not for production. Each one is explained on
[Lab and Secure profiles](../concepts/profiles.md).

## Install the lab

**Install the lab** at the top right asks once more before it starts (*Install the lab?*). The question names
the number of servers and says whether the servers will be hardened.

![The question before the installation starts](../assets/window/14-install-confirm.png)

After **Install** the window says *Starting the installation...* and stays usable while the installer checks
the plan and the installer files and starts its own process. Then the [installation page](run.md) opens.

An installation cannot be undone from the window. To start again, reset the servers to their clean state.
