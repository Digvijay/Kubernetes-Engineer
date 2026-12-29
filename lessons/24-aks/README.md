# 24. AKS: a cluster that somebody else operates

[Previous: AI workloads](../23-ai-workloads/README.md) | [Course home](../../README.md) | [Next: Capstone](../../capstone/README.md)

**Time:** 75 to 90 minutes | **Runs on:** the course cluster and a second local one; Azure is optional | **You need:** lessons 14, 19 and 21

**After this lesson you can** say what a managed cluster takes off your hands and what it does not, choose
between AKS Automatic and AKS Standard, read a small Bicep file for a cluster, let a Pod sign in to Azure
without a password, and prove that your files run on the version your provider offers.

> **What was tested, and what was not.** The Azure commands in this chapter were **not run** for the course, and
> no Azure resources were created. The Bicep file was compiled with `az bicep build`, which needs no account. The
> facts about AKS come from Microsoft Learn, read in December 2026. Everything about the Kubernetes files was
> run, on two local clusters: v1.38, and v1.37, the newest version AKS offered at that time.

## In plain words

Imagine a small radio station. It could own everything: the building, the transmitter on the hill, the
generator, the licence paperwork. Some stations do, and employ an engineer who climbs the mast in winter.

Most rent the technical side from a transmission company. The mast, the power and the spare parts are now
somebody else's concern, day and night. The programme is not. If the presenter plays the wrong tape, the
signal is perfect and the show is still bad. The transmission company also decides which equipment it
supports, and announces when old equipment will be switched off. You can choose a convenient week. You cannot
choose never.

A managed Kubernetes service is that contract. **Azure Kubernetes Service (AKS)** keeps the machinery on the
air. What goes out on it, who may enter the studio, and what the evening costs, remains yours.

## Words you will meet

| Word | Meaning |
|---|---|
| Managed cluster | A cluster whose control plane is run by a provider |
| AKS Standard | The classic form: you choose node sizes, networking and add-ons |
| AKS Automatic | A form with most choices made for you, including the nodes |
| Node pool | A group of nodes of the same size and settings |
| Bicep | A language that describes Azure resources, as YAML describes Kubernetes objects |
| Resource group | A folder for Azure resources that can be deleted as a whole |
| Entra ID | Microsoft's identity service for people and programs |
| Managed identity | An identity in Entra ID for a program, without a password to look after |
| Workload identity | The link between a Kubernetes ServiceAccount and such an identity |
| Preview, GA | Early access without full support, and general availability with it |

## The problem

Everything in this course ran in containers on your machine. For a real service, count what lessons 02, 09
and 21 asked of you: three control plane nodes in different buildings, etcd with backups that were restored at
least once, certificates that expire, a new Kubernetes version every four months. That is a job for several
people, and none of it books a ferry.

Moving to a managed service raises new questions. What is still my job? Which of my files will not work
there? And why does it offer v1.37, when this course uses v1.38?

## How it works: who does what

![Three columns. Azure does: control plane, etcd with a backup every 30 minutes, physical machines, node repair. Azure provides and you decide: version upgrades, node images, node scaling, Entra ID sign-in. You do: applications, RBAC and pod security, network policies, data backup and cost.](images/who-does-what.png)

The left column is a real relief. The API server, the scheduler and etcd are not in your account, and you
cannot see them as Pods. That also means that you cannot change their flags. The feature gates that lesson 23
used in a cluster of its own are not yours to set here.

The middle column deserves the most attention. AKS publishes new node images every week, and does not support
images older than 90 days. If you never let them in, nobody does it for you. The same goes for versions, with one
change that is worth a note in your calendar: from **June 2027**, AKS upgrades clusters that have stayed on an
unsupported version past a 60 day grace period, and that upgrade does not wait for your maintenance window.

One sentence about etcd surprises people. AKS backs it up every 30 minutes, for its own recovery. You cannot
request a copy or a restore. If somebody deletes a namespace, that backup will not help you. Keep your files in
Git (lesson 20) and back up your volumes yourself.

## Automatic or Standard

| | AKS Automatic | AKS Standard |
|---|---|---|
| Nodes | Created to fit your Pods, by node auto-provisioning | You define node pools |
| System nodes | Run and hosted by AKS | A node pool that you pay for and manage |
| Upgrades | Automatic, to the minor version before the newest | Your choice of channel, manual by default |
| Networking | Azure CNI Overlay with Cilium | You choose |
| Entra ID sign-in, workload identity | Always on | You switch them on |
| Rules for workloads | Enforced, including baseline Pod Security | Optional |
| Uptime agreement | Included, and one for Pods becoming ready | With the Standard or Premium tier |

Microsoft recommends Automatic for most production workloads, and for a team without a platform engineer that
is good advice. Lessons 08, 12 and 15 pay off here. Nodes are chosen from your **resource requests**, so wrong
requests now buy wrong machines, and a Pod that breaks the enforced rules, such as a privileged one, is refused.

Choose Standard when you need Windows nodes, a particular network design, or control over each node pool. You
cannot convert a Standard cluster into an Automatic one, so decide before you build.

## Why the provider is one version behind

The course cluster runs v1.38, which was released on 16 December 2026. The AKS release calendar looked like
this at the end of December:

| Version | Released | AKS preview | AKS general availability | End of support |
|---|---|---|---|---|
| 1.36 | April 2026 | May 2026 | June 2026 | June 2027 |
| 1.37 | August 2026 | September 2026 | October 2026 | October 2027 |
| 1.38 | December 2026 | planned: November 2026 | planned: February 2027 | not announced |

Two months between a release and general availability is normal, and it is not idleness. A cluster is more than
Kubernetes. The provider has to release matching network and storage drivers, node images and add-ons, test
upgrades from the older versions, and roll everything out region by region. The preview date for 1.38 lies
before the release itself, which shows how to read such a calendar: as a plan.

You gain something from the delay. The first patch releases arrive before you do. And AKS Automatic is more
careful still, since it stays on the minor version before the newest one supported.

What follows for you is one rule: **develop and test on the version you will run.** Ask your region:

```bash
az aks get-versions --location westeurope --output table
```

## Prove that your files are portable

Our lesson files are split with Kustomize (lesson 19). `manifests/base` is the same everywhere: the booking
Deployment with its Service and disruption budget, and an archive with a disk.
[manifests/overlays/aks](manifests/overlays/aks/kustomization.yaml) lists what really differs, and it is short:

| Difference | Local | AKS |
|---|---|---|
| Where images come from | Loaded onto the nodes | A registry, `EXAMPLE.azurecr.io/ferry/booking` |
| How traffic gets in | Port forwarding | `type: LoadBalancer`, here with a private address |
| Who the app is to Azure | Nobody | An annotation and a label for workload identity |
| The disk | Default storage class | Default storage class, not named in the file |

The last row is deliberate. The archive asks for 1Gi and names no storage class. Every cluster has its own names
for them (`standard` on kind, `managed-csi` on AKS), and a file that mentions one works in one place only.

Now for the proof. The project behind kind publishes an image for v1.37, so you can have the version of your
provider on your own machine:

```bash
kind create cluster --name ferry-137 --image kindest/node:v1.37.0 --wait 180s
kind load docker-image --name ferry-137 ferry/booking:v1
kubectl create namespace lesson-24
kubectl config set-context --current --namespace lesson-24
kubectl apply -k lessons/24-aks/manifests/overlays/local
kubectl rollout status deployment/booking
kubectl rollout status statefulset/archive
kubectl get statefulset,pvc,poddisruptionbudget
```

```text
NAME                       READY   AGE
statefulset.apps/archive   1/1     8s

NAME                                   STATUS   CAPACITY   ACCESS MODES   STORAGECLASS   AGE
persistentvolumeclaim/data-archive-0   Bound    1Gi        RWO            standard       8s

NAME                                 MIN AVAILABLE   MAX UNAVAILABLE   ALLOWED DISRUPTIONS   AGE
poddisruptionbudget.policy/booking   N/A             1                 1                     8s
```

The AKS version of the files cannot run here, because the registry does not exist. The API server can still
check it completely, without storing anything:

```bash
kubectl create namespace ferry
kubectl apply -k lessons/24-aks/manifests/overlays/aks --dry-run=server --validate=strict
```

```text
serviceaccount/booking created (server dry run)
service/archive created (server dry run)
service/booking created (server dry run)
deployment.apps/booking created (server dry run)
statefulset.apps/archive created (server dry run)
poddisruptionbudget.policy/booking created (server dry run)
```

## The same file, accepted twice, working once

Is "it was accepted" enough? We ran one more file on both clusters. It uses `lifecycle.stopSignal`, which lets a
Pod choose the signal it is stopped with. That field is beta and on by default in v1.38, and alpha and off
in v1.37. The container answers the signal by writing a line and leaving:

| | v1.38 | v1.37 |
|---|---|---|
| `kubectl apply` | `created` | `created` |
| `kubectl rollout status` | `successfully rolled out` | `successfully rolled out` |
| `stopSignal` in the stored object | `SIGUSR1` | absent |
| Deleting the Pod takes | 2.3 s | 12.7 s |
| Last line in the log | `ringing the bell, then leaving` | none |

No error, no warning. The older API server knows the field, but its feature is off, so the field is dropped.
The Pod gets the ordinary signal, which this program ignores, and is killed when its ten seconds are over. In
a real service those would be the bookings that were never saved.

This is the honest answer to "will it work on AKS?". Not whether the file is accepted, but whether everything
you wrote **is still there** after the server has stored it, and whether the behaviour is the same. The test in
[verify.sh](verify.sh) checks both, on both versions. Put the version of your provider into it, and run it in
your pipeline.

## Describe the cluster as a file

[infra/main.bicep](infra/main.bicep) describes an AKS Standard cluster, a registry, and an identity for the app.
The parts that carry a decision:

```bicep
resource cluster 'Microsoft.ContainerService/managedClusters@2026-09-01' = {
  sku: { name: 'Base', tier: tier }              // Free for learning, Standard for production
  properties: {
    kubernetesVersion: kubernetesVersion         // '1.37'
    disableLocalAccounts: true                   // only Entra ID, no shared admin file
    aadProfile: { managed: true, enableAzureRBAC: true, adminGroupObjectIDs: [adminGroupObjectId] }
    oidcIssuerProfile: { enabled: true }
    securityProfile: { workloadIdentity: { enabled: true } }
    networkProfile: {
      networkPlugin: 'azure'
      networkPluginMode: 'overlay'
      networkDataplane: 'cilium'
      networkPolicy: 'cilium'
    }
    autoUpgradeProfile: { upgradeChannel: 'patch', nodeOSUpgradeChannel: 'NodeImage' }
  }
}
```

An Automatic cluster is far shorter, because most of this is decided for you:

```bicep
resource cluster 'Microsoft.ContainerService/managedClusters@2026-09-01' = {
  name: 'ferry'
  location: resourceGroup().location
  sku: { name: 'Automatic' }
  identity: { type: 'SystemAssigned' }
}
```

You can check a Bicep file without an Azure account. You do need the Azure CLI, which is **not** in the course's dev
container. [Install it](https://learn.microsoft.com/cli/azure/install-azure-cli) if you want to try this, or
read on:

```bash
az bicep build --file lessons/24-aks/infra/main.bicep --stdout > /dev/null && echo "compiles"
```

```text
compiles
```

A warning from our own work: the first draft of this file had a system node pool with one node of 2 vCPUs. It
compiled without a word. The documentation says that a system pool needs at least two nodes, with at least 4
vCPUs each. The compiler knows the names and types of the settings, and not the rules of the service. The next
step, `what-if`, asks Azure itself, and still changes nothing.

### Create it (not run for this course)

These commands create resources that cost money. Replace the values in angle brackets.

```bash
az login
az group create --name ferry-course --location westeurope
az deployment group what-if --resource-group ferry-course \
  --template-file lessons/24-aks/infra/main.bicep --parameters adminGroupObjectId=<group-id>
az deployment group create --resource-group ferry-course --name ferry \
  --template-file lessons/24-aks/infra/main.bicep --parameters adminGroupObjectId=<group-id>

az acr build --registry <registry-name> --image ferry/booking:v1 --build-arg VERSION=v1 app
az aks get-credentials --resource-group ferry-course --name <cluster-name>
az aks install-cli                            # installs kubectl and kubelogin, if you lack them
kubelogin convert-kubeconfig -l azurecli      # sign in with the Azure CLI
```

The overlay in this repository still contains two placeholders: the registry `EXAMPLE.azurecr.io` and a client ID
of zeros. Applied like that, no Pod could pull its image and none could sign in. Read the real values from the
deployment, put them into the file, and look at the result before you apply it:

```bash
az deployment group show --resource-group ferry-course --name ferry --query properties.outputs
overlay=lessons/24-aks/manifests/overlays/aks
sed -i -e 's/EXAMPLE.azurecr.io/<registryLoginServer>/' \
  -e 's/00000000-0000-0000-0000-000000000000/<appIdentityClientId>/' "$overlay/kustomization.yaml"
kubectl kustomize "$overlay" | grep -E 'image:|client-id'

kubectl create namespace ferry
kubectl apply -k "$overlay"
```

The same outputs contain the name of the cluster for the commands above. From here on, everything is the `kubectl`
you know.

## Identity, twice

Two different questions are called "identity" here, and it helps to keep them apart.

**Who are you, dear colleague?** With `disableLocalAccounts`, there is no shared administrator file any more.
People sign in with Entra ID. What they may do is decided either by Azure role assignments, as in our Bicep file
(for example *Azure Kubernetes Service RBAC Reader* on one namespace), or by the RoleBindings of lesson 14 with
Entra groups as subjects. The first keeps all permissions in one place, the second keeps them next to your
other YAML. When someone leaves the company, both stop working on the same day.

**Who is this Pod?** The booking service wants to write to Azure Storage. The old way was a key in a Secret, which
someone has to rotate and someone will leak. **Workload identity** needs no key:

![Workload identity in five steps. The cluster gives the Pod a signed token. The app sends it to Entra ID. Entra ID checks the signature and the name of the ServiceAccount. It returns an Azure token, and the app uses that to call Azure Storage.](images/workload-identity.png)

You met the first half in lesson 14: every Pod can have a short-lived token that names its ServiceAccount. The
Bicep file tells Entra ID to trust exactly one name from exactly one cluster:

```bicep
issuer: cluster.properties.oidcIssuerProfile.issuerURL
subject: 'system:serviceaccount:ferry:booking'
```

On the Kubernetes side it takes an annotation on the ServiceAccount
(`azure.workload.identity/client-id`) and a label on the Pod (`azure.workload.identity/use: "true"`). A webhook of
AKS sees the label and adds the token file and some environment variables. The Azure SDKs find them by themselves,
through `DefaultAzureCredential`. A typing mistake in the namespace or the name means no match, and the sign-in
fails. That strictness is the point.

## Networking, nodes and cost

**Pod networking.** Take **Azure CNI Overlay** unless you have a reason not to. Pods get addresses from a range
of their own, so they use up none in your company network. If systems outside must reach Pods directly, use
Azure CNI Pod Subnet. Older guides use kubenet, which retires on 31 March 2028. With the Cilium data plane, the
NetworkPolicies of lesson 16 are enforced.

**Traffic from outside.** What you learned in lesson 11 carries over: the application routing add-on now
implements the Gateway API, with the class `approuting-istio`. Support for the older managed NGINX add-on ended
in November 2026, so do not start with it.

**Node pools.** Separate the system from your apps, as the Bicep file does: a taint keeps your Pods away from the
nodes that run DNS. Add a pool for special needs, such as GPUs, and let it scale to zero when it is idle.

**Scaling.** Lesson 13 scaled Pods. Nodes have to follow. The **cluster autoscaler** adds nodes to a pool when a
Pod is `Pending` for lack of room, and removes underused ones. **Node auto-provisioning**, based on the
open-source project Karpenter, goes further and chooses the size of the machine for the Pods that wait. Both look
at requests, not at use.

**Other integrations.** Managed Prometheus and Grafana take the metrics of lesson 17. Key Vault can provide
secrets as files. Azure Policy checks the objects in many clusters centrally. For models, there is a managed
add-on based on KAITO. Each is optional on Standard. Add one when you need it.

**Cost.** You pay for nodes, whether Pods use them or not. In the Free tier the control plane costs nothing and has no
uptime guarantee; the Standard tier has a price per hour. Then come disks, load balancers, outgoing traffic, and
log storage, which is easily forgotten. Look up current prices in the
[Azure calculator](https://azure.microsoft.com/pricing/calculator/), set a budget alert before the first
deployment, and switch off what you do not use:

```bash
az aks stop  --resource-group ferry-course --name <cluster-name>   # nodes and control plane stop
az aks start --resource-group ferry-course --name <cluster-name>
```

A stopped cluster keeps its objects for up to 12 months. You no longer pay for compute, but you do for its disks.
Clusters with node
auto-provisioning, which includes every Automatic one, cannot be stopped.

## Design guidance

- **Start with Automatic,** and move to Standard when you can name the setting you miss.
- **Keep the base free of cloud details.** Put them in an overlay. If the overlay grows large, ask why.
- **Test on the version you deploy to,** and test the next one before the provider moves you.
- **Create clusters only from files.** A cluster made by clicking cannot be made again.
- **Allow no secrets for Azure services.** If a Pod has a storage key, ask why it is not using workload identity.
- **Plan the next upgrade on the day you create the cluster.** Choose a channel and a maintenance window.
- **Use two small clusters before one large one** when teams or environments must not disturb each other.

### When AKS is the wrong choice

For one web application and a database, Azure Container Apps or App Service need less care, and nobody has to read
this course to operate them. Kubernetes earns its price when you have many services, need its ecosystem, or have to
run on more than one provider.

## Common mistakes

| What you see | Likely cause | Fix |
|---|---|---|
| `ImagePullBackOff` right after moving to AKS | The image name is local, or the nodes may not pull | Use the registry name; assign `AcrPull` to the kubelet identity |
| A setting works locally and has no effect on AKS | Its feature is off in the older version and the field was dropped | Test on the provider's version, read the object back |
| A PVC stays `Pending` | The file names a storage class that does not exist there | Leave the name out, or set it in the overlay |
| Bicep compiles, the deployment is refused | The compiler does not know the rules of the service | Run `what-if` first |
| The Pod cannot sign in to Azure | Namespace or ServiceAccount differ from the federated credential, or the label is missing | Compare all three, character by character |
| Your Pods stay `Pending` with free system nodes | The taint `CriticalAddonsOnly` keeps them out, as intended | Add a user node pool |
| The bill continues after deleting the Deployment | You pay for nodes, not for Pods | Scale down, stop, or delete the resource group |

## Break it, then fix it

Deploy the file from the experiment on your local v1.37 cluster and stop its Pod:

```bash
kubectl apply -f lessons/24-aks/manifests/broken.yaml
kubectl rollout status deployment/harbour-bell
time kubectl delete pod -l app=harbour-bell
```

It takes more than ten seconds. On v1.38 the same file needs two or three. Find the difference with `kubectl`, and change
the file so that it behaves the same on both versions.

<details>
<summary>Hint</summary>

Compare `lifecycle` in the file with `lifecycle` in the stored Deployment. Then ask which signal a container
receives on every version, without any setting.

</details>

<details>
<summary>Solution</summary>

```bash
kubectl get deployment harbour-bell -o jsonpath='{.spec.template.spec.containers[0].lifecycle}'
```

It prints nothing on v1.37. The field was dropped, so the container gets the default signal, `TERM`, for which the
script has no handler.

Do not depend on the new field. Handle the signal that exists everywhere: change `USR1` to `TERM` in the `trap`
line, and remove `lifecycle`. If you cannot change the program, set `STOPSIGNAL` in its Dockerfile, which works on
every version. Come back to `stopSignal` when your provider runs v1.38.

</details>

## The story so far

The booking service has come from one lonely Pod to a system that updates itself in front of its users, survives
lost machines, protects its data, and is described entirely in files. Those files run on your laptop and, with one
small overlay, on a cluster that somebody else keeps on the air. In the capstone you put it all together
yourself.

## Trade-offs

| Choice | You gain | You pay |
|---|---|---|
| Managed control plane | No etcd, no certificates, no night shift | No flags, no feature gates, versions on their calendar |
| AKS Automatic | Good defaults, no node pools | Less control, cannot be stopped |
| AKS Standard | Every choice | You have to make every choice |
| Workload identity | No stored keys | A chain of exact names to configure |
| Overlay networking | Saves addresses | Pods not directly reachable from outside |
| Staying on the newest version | New features, longest support | You find the problems first |

## Check yourself

**1. A colleague deletes a namespace on AKS by mistake. The provider backs up etcd every 30 minutes. Can they
restore it?**

<details>
<summary>Answer</summary>

No. That backup serves the recovery of the platform, and you cannot request a restore. You recreate the objects
from Git and restore the volumes from your own backup.

</details>

**2. Why did the test file work on v1.38 and lose a setting on v1.37, although both said `created`?**

<details>
<summary>Answer</summary>

The API server of v1.37 knows the field, but the feature behind it is alpha and off. Fields of disabled features
are dropped without an error. Read the object back, or test the behaviour.

</details>

**3. What does workload identity replace, and what exactly does Entra ID trust?**

<details>
<summary>Answer</summary>

It replaces stored keys and passwords. Entra ID trusts tokens that are signed by one particular cluster and name
one particular ServiceAccount in one particular namespace.

</details>

**4. On AKS Automatic, your Pods request 4 CPUs and use 0.2. What happens?**

<details>
<summary>Answer</summary>

Nodes are chosen from requests, so machines are created for 4 CPUs per Pod, and you pay for them. Correct
requests are now a matter of money.

</details>

**5. Your cluster has the upgrade channel `patch`. Are you safe from running an unsupported version?**

<details>
<summary>Answer</summary>

No. `patch` stays within the current minor version, and each one is supported for about a year. You still have to
plan the step to the next minor version, at least once a year.

</details>

## Key points

- A managed service runs the control plane. Applications, permissions, backups and cost stay with you.
- Providers offer a new version about two months after its release. Test on the version you will run.
- "Accepted" is not "working": fields of disabled features vanish without a message.
- Keep one base for all clusters, and a short overlay for what differs.
- Compiling a Bicep file checks types, not the rules of the service. Use `what-if`.
- Workload identity lets a Pod sign in to Azure without a stored secret.
- You pay for nodes, not for Pods.

## Clean up

```bash
kind delete cluster --name ferry-137
kubectl config use-context kind-ferry
```

If you created anything in Azure, delete the whole resource group, and check that it is gone. AKS puts nodes and
load balancers into a second group, whose name starts with `MC_`, and removes that one too.

```bash
az group delete --name ferry-course
az group list --query "[?contains(name, 'ferry')].name" --output tsv
```

To check everything in this lesson automatically (needs no Azure account): `bash lessons/24-aks/verify.sh`

## Read more

- [Support policies: who is responsible for what](https://learn.microsoft.com/azure/aks/support-policies)
- [Supported Kubernetes versions in AKS](https://learn.microsoft.com/azure/aks/supported-kubernetes-versions)
- [AKS Automatic](https://learn.microsoft.com/azure/aks/intro-aks-automatic)
- [Workload identity on AKS](https://learn.microsoft.com/azure/aks/workload-identity-overview)
- [AKS networking options](https://learn.microsoft.com/azure/aks/concepts-network-cni-overview)
- [Kubernetes version skew policy](https://kubernetes.io/releases/version-skew-policy/)
