---
name: research-servers
description: "How to work on the research servers rigel and vega (Initial Force): where data, venvs and caches go, which job system to use (Slurm, Ray), GPU sharing, lake batches and cleanup. Use before you ssh to rigel or vega, submit a Ray job or an sbatch job there, copy data or install anything there, or write a script or brief that will run there."
---

# Research servers rigel and vega

The full guide is in the monorepo: `docs/infra/research-servers-usage.md`
(https://github.com/InitialForce/monorepo/blob/master/docs/infra/research-servers-usage.md).
Read it before you start work on these servers. Its setup facts (hardware, encryption, Ray
cluster, access) are in `docs/infra/gpu-compute-servers.md` next to it. Jonatan Riise
maintains both servers. The guide says agents never run `sudo` there. Oystein's own agents
have an exception, see the `sudo` rule below.

The rules that cause the most trouble when missed:

- Data, venvs and caches go under `/data/research/<user>/`, never in your home folder or
  elsewhere on `/`. Set the cache variables from the guide before the first install.
- Lake batches go in `/data/research/<project>/<batch-id>/` with a `MANIFEST.yaml`. The
  servers hold batches for a limited time and are never the only copy. Results go back to
  the lake within 7 days.
- Slurm is the only GPU scheduler (`batch` opened 2026-12-09). Run GPU work only through
  `sbatch` or `srun`, never through Ray or by hand over ssh. Never ask Ray for a GPU
  (`--entrypoint-num-gpus`, `num_gpus` in a task or actor).
- Stop only jobs that your own session started. Never stop, hold or change a job of
  somebody else, also when your account or a web page would let you. Ask its owner.
- Ray runs every job as the `ray` user in a container that cannot see `/data/research`.
  Never put athlete data in `/data/ray-scratch`.
- IPN study data may be processed on rigel or vega, only through Slurm as yourself, never
  through Ray.
- Check `nvidia-smi` before GPU work. Never kill a process you did not start.
- Oystein's agents may run `sudo` there (Oystein, 2026-12-25), for access and config fixes
  their task needs. Tell manager-security what you changed. Root does not widen the other
  rules here: leave other people's jobs, processes and data alone, and follow the data rules
  and any data hold. Changes to services, disks, Slurm or Ray settings still go through
  Jonatan, unless Oystein asked for that change. A reboot needs Oystein's yes first.
- When a project ends, follow the guide's cleanup steps.
