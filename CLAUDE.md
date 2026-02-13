# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Overview

This is a learning project for MySQL master-slave replication. It contains MySQL configuration files (`my.cnf`) for setting up replication between a master and slave instance.

## Structure

- `master/my.cnf` — MySQL config for the master node (binary logging enabled, `server_id=2`)
- `slave/` — Intended for the slave node configuration (not yet created)

## Notes

- The master config enables binary logging (`log_bin=mysqk-logbin`) which is required for replication. Note the possible typo: `mysqk-logbin` may be intended as `mysql-logbin`.
- Configs target a Docker/container environment (socket paths under `/var/run/mysqld/`, `skip-name-resolve`, `host-cache-size=0`).
