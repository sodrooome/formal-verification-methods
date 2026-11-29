import asyncio
import os
import uuid
import httpx
import pytest
from dotenv import load_dotenv

load_dotenv()

BASE_URL = os.getenv("BASE_URL")
JOB_ID = os.getenv("JOB_ID")
USER_EMAIL = os.getenv("USER_EMAIL")
USER_PASSWORD = os.getenv("USER_PASS")
PLATFORM_ID = os.getenv("PLATFORM_ID")


def return_auth_token() -> httpx.Response:
    payload = {
        "email": USER_EMAIL,
        "password": USER_PASSWORD,
        "platformId": PLATFORM_ID,
    }
    response = httpx.post(url=f"{BASE_URL}/auth/login", json=payload)
    if response.status_code != 200:
        return response.raise_for_status()
    else:
        return response.json()["token"]


async def application_job_count(client: httpx.AsyncClient, job_id: str) -> int:
    """How many times job_id appears in this user's applied list."""
    response = await client.get(f"{BASE_URL}/jobseekers/applied/list")
    response.raise_for_status()
    applied_ids = response.json().get("jobId") or []
    # Compare as strings, the env var is a str so the API may return ints
    return sum(1 for applied in applied_ids if str(applied) == str(job_id))


@pytest.mark.parametrize("concurrency", [2, 5, 10])
def test_concurrent_apply_records(concurrency):
    token = return_auth_token()
    headers = {"Authorization": f"Bearer {token}"}

    async def run():
        async with httpx.AsyncClient(
            base_url=BASE_URL, headers=headers, timeout=15
        ) as client:
            key = str(uuid.uuid4())
            barrier = asyncio.Barrier(concurrency)

            async def apply_at_once():
                await barrier.wait()
                payload = {
                    "jobIds": [
                        JOB_ID
                    ],  # assuming this job ID has already been applied to
                    "expectedSalary": "2500",
                    "expectedSalaryCur": "MYR",
                    "coverLetter": "",
                }
                return await client.post(
                    f"/jobs/bulk-apply", json=payload, headers={"idempotency-key": key}
                )

            response = await asyncio.gather(
                *(apply_at_once() for _ in range(concurrency))
            )

            assert all(resp.status_code in (202, 304, 409) for resp in response), [
                resp.status_code for resp in response
            ]

            count = await application_job_count(client, JOB_ID)
            assert count == 1, (
                f"Expected exactly 1 application for job {JOB_ID}, found {count}"
            )

    asyncio.run(run())
