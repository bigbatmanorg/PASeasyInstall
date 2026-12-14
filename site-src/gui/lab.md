# Step 1: Lab

*What should the lab have?* Give the lab a name, pick the Vault and set how many of each component to install.
The card **This lab needs** on the right lists the servers that follow from your choice, Windows or Linux, and
about how long the installation takes.

![The Lab step: the name, the Vault choice, one line per component and the servers the lab needs](../assets/window/06-lab.png)

## Name of the lab

Installations are listed under this name. Letters, digits, dot, dash and underscore.

## The Vault

- **New Vault**: one Vault server.
- **New Vault with DR**: a Vault and a DR Vault that replicates it.
- **Vault I already have**: no Vault is installed, the components are added to a Vault that exists. Choose at
  least one component then.

Both new Vault choices need fresh servers. More: [Vault](../components/vault.md), [DR Vault](../components/dr.md).

## The components

One line per component: what it is, whether its server is Windows or Linux, and **-** and **+** for how many.

| Line | Component |
|---|---|
| PVWA, web portal | [PVWA](../components/pvwa.md) |
| CPM, password changes | [CPM](../components/cpm.md) |
| PSM, session recording | [PSM](../components/psm.md) |
| PSMP, SSH sessions | [PSM for SSH](../components/psmp.md) |
| HTML5 Gateway, sessions in the browser | [HTML5 Gateway](../components/html5gw.md) |
| PTA, threat analytics | [PTA](../components/pta.md) |

A new lab starts with one PVWA, one CPM and one PSM. Zero leaves a component out. Up to four of each; two of
each were tested, and the Vault license decides how many can register. PTA is the exception: one per lab (see
[PTA](../components/pta.md)).

**Next: media** does not go on while something does not fit. The window says what, for example:

- PTA connects to PVWA: add a PVWA.
- The HTML5 Gateway opens PSM sessions and is entered into PVWA: add a PVWA, and with a new Vault also a PSM.

Whether your media holds an installer for everything you chose is looked at on the next step.

## Server for CPM

In a lab with PVWA and CPM, **Install CPM on the PVWA server (one server less)** is switched on. Switch it off
to give CPM a server of its own; the Servers step then has one more line.

## Server for the HTML5 Gateway

In a lab with PSMP and an HTML5 Gateway, **Install the HTML5 Gateway on the PSM for SSH server (one server
less)** is switched on. Switch it off to give the gateway a Linux server of its own; the Servers step then has
one more line. Without a PSMP in the lab the gateway always has a server of its own.

## More options: Active Directory, hardening

Press the line **More options: Active Directory, hardening** under the components.

![More options of the Lab step: the domain choices and the vendor hardening](../assets/window/07-lab-more.png)

### Active Directory

- **No domain**: the servers stay as they are.
- **New domain**: one more server becomes the domain controller of a new forest. The PVWA, CPM and PSM servers
  join it before they are installed (they restart once), and at the end the CyberArk hardening GPOs from the
  vendor packages are imported and applied to them.
- **A domain I already have**: the PVWA, CPM and PSM servers join it. Its GPOs are not touched. On the Servers
  step you enter the address of one of its DNS servers and a domain account that may join computers.

With a domain, enter its **DNS name of the domain**, for example `pam.lab`. Vault servers are never joined to
a domain. More: [Active Directory](../components/ad.md).

### Hardening

**Apply the vendor hardening** is off by default: everything is installed and registered, and the servers keep
their Windows and Linux settings. Switched on, every server is also hardened the way CyberArk prescribes (the
Vault firewall and services, PVWA, CPM, PSM, PSMP, and the hardening GPOs of a new domain), after the
installation works. The summary before the installation and the question **Install the lab?** say which of the
two the lab gets. More: [Lab and Secure profiles](../concepts/profiles.md).

Next: [Step 2: Media](media.md).
