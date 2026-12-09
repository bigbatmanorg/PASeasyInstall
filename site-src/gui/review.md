# Step 4: Install

*Review and install.* Read what will be installed, then press **Install the lab**. Until you press it and
confirm, nothing is changed on any server.

![The Install step: the plan on the left, the summary and the Install button on the right](../assets/window/12-review.png)

## The plan

The line at the top says roughly how long the installation takes. The card **Plan** on the left has one line
per component: its number, what it is, on which server (address and name), and which installer file is used.
The card on the right sums the lab up (name, Vault, number of servers, hardening, domain, time) and holds
**Install the lab**, so the button is in view however long the plan is.

The numbers are the order of the plan, not a waiting line: the servers are installed at the same time
([Servers at the same time](../concepts/parallel.md)).

If the plan has problems, the page says *The plan has problems. Nothing can be installed until they are solved*
and lists them under **To solve**; there is no Install button then. Go **Back**, correct the entry and come here
again.

## Lab shortcuts

The window always uses the Lab profile: it relaxes a few things compared with a production installation, for
example self-signed certificates or remote desktop to the Vault from this computer. They are fine for a lab and
not for production. Each one is explained on [Lab and Secure profiles](../concepts/profiles.md).

If you switched off *Apply the vendor hardening* on the Servers step, an amber box above the summary says so:

![The warning that the servers will not be hardened](../assets/window/13-review-not-hardened.png)

## Save the lab file

**Save the lab file...** at the top of the page (and in the navigation on the left) writes the lab and its
servers as a JSON file, without any password. Open it again with **Open a saved lab file** on the start page,
with `Start-PASeasyInstall -Config <file>`, or install it from the prompt with `Install-PASLab -Path <file>`.

With **Advanced** on, the card **The same from PowerShell** under the summary shows the commands that build the
same lab from the prompt.

## Install the lab

**Install the lab** asks once more before it starts (*Install the lab?*). The question names the number of
servers, and it repeats the warning when the servers will not be hardened.

![The question before the installation starts](../assets/window/14-install-confirm.png)

After **Install** the window says *Starting the installation...* and stays usable while the installer checks
the plan and the installer files and starts its own process. Then the [installation page](run.md) opens.

An installation cannot be undone from the window. To start again, reset the servers to their clean state.
