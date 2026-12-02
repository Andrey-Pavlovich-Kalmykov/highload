FROM python:3.12-alpine

WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

COPY rate_limiter_load.py .
CMD ["python", "-u", "rate_limiter_load.py"]
