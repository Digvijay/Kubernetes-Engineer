# Kubernetes Engineer

A hands-on course for software engineers who want to run applications on Kubernetes and understand what
happens when they do. No Kubernetes or container experience needed. 24 lessons and a capstone on
**Kubernetes 1.38**, on a real three-node cluster inside a dev container. No cloud account needed.

![Course map in six stages: foundations, real applications, secure and operate, deliver, extend and the capstone, each making one booking service run better.](images/course-map.png)

## How each lesson works

- **Plain words first.** Every chapter opens with an everyday explanation and the new terms.
- **Then the real thing.** The YAML, the commands and the output they gave on this cluster, including
  the failures.
- **Break it, then fix it.** Each lesson has a broken file to repair, with a hint and a solution you
  can unfold.
- **Check yourself.** Questions with answers you can unfold.
- **Proof.** `verify.sh` runs the lesson and checks what the chapter claims.

You can read a chapter without running anything. Terms are collected in the [glossary](GLOSSARY.md).

## Choose your path

| If you | Read | About |
|---|---|---|
| Want the whole course | All lessons in order, then the capstone | 38 hours |
| Are new and want an app running well | 01 to 08 | 10 hours |
| Want to be ready for production | 01 to 10, 12, 14 to 16, 21, then the capstone | 24 hours |
| Already deploy to Kubernetes and now operate it | 02, 08, 12 to 18, 21. Open an earlier lesson when one assumes something new to you | 15 hours |

## Start

**GitHub Codespaces** (nothing to install): choose **Code > Codespaces > Create codespace** and pick a
machine with at least 4 cores and 16 GB of memory.

**Local**: open the folder in VS Code with Docker and the Dev Containers extension, then choose
**Reopen in Container**.

The first start creates the cluster. Kubernetes 1.38 is newer than the ready-made images of
[kind](https://kind.sigs.k8s.io/), the tool that runs the cluster, so the script builds one from the
official release. The first start took three and a half minutes in our test with 4 cores and 16 GB. Later
starts bring the same cluster back in well under a minute. Check that three nodes are ready:

```bash
kubectl get nodes
bash lessons/04-deployments/verify.sh
```

Run every command in the course from the top folder of the repository, unless a lesson says otherwise.

Open [lesson 01](lessons/01-why-kubernetes/README.md) and begin.

## Lessons

### Part 1. Foundations

| # | Lesson | You learn |
|---|---|---|
| 01 | [Why Kubernetes](lessons/01-why-kubernetes/README.md) | Containers, and what is left to solve after them |
| 02 | [Cluster anatomy](lessons/02-cluster-anatomy/README.md) | Which part does what, seen by switching parts off |
| 03 | [Pods](lessons/03-pods/README.md) | The unit Kubernetes runs, and how to look inside |
| 04 | [Deployments](lessons/04-deployments/README.md) | Copies, updates without dropped requests, going back |
| 05 | [Services and DNS](lessons/05-services-dns/README.md) | One stable name for changing Pods |
| 06 | [ConfigMaps and Secrets](lessons/06-config-secrets/README.md) | Settings outside the image, and what a Secret protects |

### Part 2. Real applications

| # | Lesson | You learn |
|---|---|---|
| 07 | [Health and lifecycle](lessons/07-health-lifecycle/README.md) | Probes, start-up and clean shutdown |
| 08 | [Resources](lessons/08-resources/README.md) | Requests, limits, throttling and memory kills |
| 09 | [Storage and StatefulSets](lessons/09-storage-stateful/README.md) | Data that outlives a Pod |
| 10 | [Jobs, CronJobs and DaemonSets](lessons/10-jobs-daemonsets/README.md) | Work that ends, repeats, or runs everywhere |
| 11 | [Gateway API](lessons/11-gateway-api/README.md) | Letting web traffic in, routing and canaries |
| 12 | [Scheduling](lessons/12-scheduling/README.md) | Which node a Pod gets, and why it gets none |
| 13 | [Autoscaling](lessons/13-autoscaling/README.md) | As many Pods as the work needs |

### Part 3. Secure and operate

| # | Lesson | You learn |
|---|---|---|
| 14 | [Identity and permissions](lessons/14-rbac-identity/README.md) | Who may do what, and the hidden ways around it |
| 15 | [Pod security and the supply chain](lessons/15-pod-security-supply-chain/README.md) | Containers with fewer powers, images you can trust |
| 16 | [Network policy](lessons/16-network-policy/README.md) | Which Pods may talk to each other |
| 17 | [Observability](lessons/17-observability/README.md) | Logs, events, metrics and alerts |
| 18 | [Troubleshooting](lessons/18-troubleshooting/README.md) | A method, and broken cases to practise on |

### Part 4. Deliver

| # | Lesson | You learn |
|---|---|---|
| 19 | [Helm and Kustomize](lessons/19-helm-kustomize/README.md) | One application, many environments |
| 20 | [GitOps](lessons/20-gitops/README.md) | Git as the record of what runs |
| 21 | [Upgrades and maintenance](lessons/21-upgrades-maintenance/README.md) | Changing a cluster while it works |

### Part 5. Extend

| # | Lesson | You learn |
|---|---|---|
| 22 | [CRDs, operators and policy](lessons/22-crds-operators-policy/README.md) | Your own object types and rules |
| 23 | [AI workloads](lessons/23-ai-workloads/README.md) | Sharing devices, starting groups of Pods together |
| 24 | [AKS](lessons/24-aks/README.md) | What changes when someone else runs the cluster |

**[Capstone](capstone/README.md):** run the booking service to a written brief. A script then causes
trouble on a live cluster and grades what your service does.

Every lesson uses one scenario: the booking service of a fictional ferry company, a small app in
[app/](app/main.go) that you never have to change.

## Cost

Nothing, apart from Codespaces time. Personal GitHub accounts include a monthly allowance, and a 4-core
machine uses it twice as fast as a 2-core one. Check
[the current quota](https://docs.github.com/en/billing/concepts/product-billing/github-codespaces) and
stop your codespace when you finish. Lesson 24 shows Azure commands that would cost money. You can
follow it without running them: its exercises work locally.

## Layout

```
lessons/NN-name/   README.md, manifests/, verify.sh
capstone/          starter, reference solution, grader
app/               the booking service
cluster/           create and remove the cluster, pinned versions
scripts/           run all checks, check the repository, build the glossary
```

## Troubleshooting

- **`kubectl` cannot connect:** run `bash cluster/up.sh`. It only does what is missing.
- **The cluster behaves strangely after experiments:** start again with
  `bash cluster/down.sh && bash cluster/up.sh`.
- **Pods stay `Pending`:** an earlier lesson may still be running. Look with `kubectl get pods -A`, then
  follow that lesson's **Clean up**.
- **`ImagePullBackOff` with `429 Too Many Requests`:** a registry is limiting downloads. Wait a few
  minutes; Kubernetes tries again by itself.
- **Out of disk space:** lessons 21, 23 and 24 create extra clusters. `kind get clusters` lists them. Only
  `ferry` should remain afterwards.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). This is a community learning project, not official Kubernetes
documentation.

## License

[MIT](LICENSE). The software that the lessons install has its own licenses.
