output "api_gateway_public_ip" {
  description = "Public IP address of the API gateway VM."
  value       = aws_instance.api_gateway.public_ip
}

output "api_endpoint" {
  description = "Base URL for the public JSON inference API."
  value       = "http://${aws_instance.api_gateway.public_ip}:${var.api_port}"
}

output "engine_private_ip" {
  description = "Private IP address of the iii engine VM."
  value       = aws_instance.engine.private_ip
}

output "worker_private_ips" {
  description = "Private IP addresses for worker VMs."
  value = {
    for role, instance in aws_instance.workers : role => instance.private_ip
  }
}
