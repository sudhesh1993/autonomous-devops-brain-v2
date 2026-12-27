output "autonomy_parameter_name" {
  value = aws_ssm_parameter.autonomy_mode.name
}

output "permissions_boundary_arn" {
  value = aws_iam_policy.boundary.arn
}
