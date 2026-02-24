# Deploy Platform

A deployment platform orchestration project.

## Components

- **API**: Node.js backend (`api/`)
- **Builder**: Dockerized build service (`builder/`)
- **Nginx**: Configuration for serving applications (`nginx/`)
- **Scripts**: Automation scripts for setup and reloading (`scripts/`)

## Getting Started

1. Ensure Docker is installed.
2. Run `docker-compose up --build` to start the platform.

## Architecture

The project uses Nginx as a reverse proxy, a Node.js API for management, and a dedicated builder service for packaging applications.
