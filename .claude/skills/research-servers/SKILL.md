---
name: research-servers
description: "How to work on the research servers rigel and vega (Initial Force): where data, venvs and caches go, which job system to use (Slurm, Ray), GPU sharing, lake batches and cleanup. Use before you ssh to rigel or vega, submit a Ray job or an sbatch job there, copy data or install anything there, or write a script or brief that will run there."
---

# Research servers rigel and vega

The full guide is in the monorepo: `docs/infra/research-servers-usage.md`
(https://github.com/InitialForce/monorepo/blob/master/docs/infra/research-servers-usage.md).
Read it before you start work on these servers. Its setup facts (hardware, encryption, Ray
cluster, access) are in `docs/infra/gpu-compute-servers.md` next to it. Jonatan Riise
maintains both servers, and every change to the servers themselves goes through him.

The rules that cause the most trouble when missed:

- Data, venvs and caches go under `/data/research/<user>/`, never in your home folder or
  elsewhere on `/`. Set the cache variables from the guide before the first install.
- Lake batches go in `/data/research/<project>/<batch-id>/` with a `MANIFEST.yaml`. The
  servers hold batches for a limited time and are never the only copy. Results go back to
  the lake within 7 days.
- Research always comes first on both servers, and the researchers' own jobs come before
  everything else (Oystein, 2026-12-27). The kind of job decides, not the user name, because
  Oystein's account runs both kinds. Order: (1) the researchers' jobs; (2) research of our
  agents (experiments, study data, model training and scoring): `--qos=low --nice` 0 to 300;
  (3) development and product work (builds, tests, CI, release work): `--qos=low --nice=10000
  --requeue`, at most 15 minutes, and only when no research job waits. Put `class=research` or
  `class=product` in `--comment`.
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
- Agents do not run `sudo` or change server settings there (Oystein, 2026-12-25), also when
  passwordless `sudo` works. The only exception is a yes from Oystein for that one task: ask
  him with the exact commands and the reason. A yes does not carry over to the next task. Tell
  manager-security what you changed. Other requests go to Oystein, who takes them to Jonatan.
- When a project ends, follow the guide's cleanup steps.
