"""Application configuration.

Values are read from the environment so the same image can run in different
deployments. Sensible defaults are provided for local development.
"""
import os

JWT_SECRET = os.getenv("JWT_SECRET", "cowork-dev-secret-change-me")
JWT_ALGORITHM = "HS256"

ACCESS_TOKEN_EXPIRE_SECONDS = 900  # 15 minutes per spec §4.8
REFRESH_TOKEN_EXPIRE_SECONDS = 7 * 24 * 60 * 60  # 7 days per spec §4.8

DATABASE_URL = os.getenv("DATABASE_URL", "sqlite:///./cowork.db")
